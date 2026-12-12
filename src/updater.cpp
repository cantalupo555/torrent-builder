#include "updater.hpp"
#include "utils.hpp"
#include "logger.hpp"
#include "output.hpp"
#include "version.hpp"
#include <nlohmann/json.hpp>
#include <filesystem>
#include <cstdlib>
#include <cstdint>
#include <cstdio>
#include <sstream>
#include <array>
#include <stdexcept>
#include <algorithm>
#include <cctype>
#include <cstring>
#include <fstream>
#include <vector>
#include <openssl/evp.h>
#include <ctime>
#include <random>

#ifdef _WIN32
#include <windows.h>
#elif defined(__APPLE__)
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <mach-o/dyld.h>
#include <cerrno>
#include <stdio.h>
#else
#include <unistd.h>
#include <sys/stat.h>
#endif

namespace fs = std::filesystem;

namespace
{
Updater::CurlExecutor g_curl_executor;
Updater::FileDownloader g_file_downloader;
Updater::ExePathProvider g_exe_path_provider;
Updater::BinaryValidator g_binary_validator;
std::string g_current_version_override;
std::optional<std::string> g_curl_path_cache;
std::optional<std::string> g_state_path_override;

#ifdef __APPLE__
// Atomically exchange two directory paths. The live library directory never
// disappears, so a crash cannot leave the installed CLI without its dylibs.
bool swap_macos_library_dirs(const fs::path &first, const fs::path &second, std::error_code &ec)
{
    // renamex_np exchanges any two paths, including a file and a directory.
    // Refuse non-directories so a stray regular file at either path cannot be
    // swapped into the live library directory (or the real libraries out).
    if (!fs::is_directory(fs::symlink_status(first, ec)))
    {
        if (!ec)
            ec = std::make_error_code(std::errc::not_a_directory);
        log_message("macOS library swap operand is not a directory: " + first.string(), LogLevel::ERR);
        return false;
    }
    if (!fs::is_directory(fs::symlink_status(second, ec)))
    {
        if (!ec)
            ec = std::make_error_code(std::errc::not_a_directory);
        log_message("macOS library swap operand is not a directory: " + second.string(), LogLevel::ERR);
        return false;
    }
    if (::renamex_np(first.c_str(), second.c_str(), RENAME_SWAP) == 0)
    {
        ec.clear();
        return true;
    }
    ec = std::error_code(errno, std::generic_category());
    return false;
}

// Presence/type checks that do not follow symlinks: fs::exists follows them,
// so a dangling symlink looks absent and a symlink to a directory looks like
// a directory. Library paths next to the binary must be real directories
// before any rename moves them into the live path.
bool path_present(const fs::path &path)
{
    std::error_code ec;
    return fs::symlink_status(path, ec).type() != fs::file_type::not_found;
}

bool is_real_directory(const fs::path &path)
{
    std::error_code ec;
    return fs::is_directory(fs::symlink_status(path, ec));
}

// Crash-phase marker carried inside a library directory. The file travels
// atomically with the directory exchange that plants it, so the marker
// always describes the set it sits in: "R" marks a rollback swap in
// progress, "U<sha256><s|m>" an update swap (hash of the binary current at
// staging, s/m for swap/move branch), "C<sha256>" a committed pairing.
// Publishing writes a sibling temp file and renames it over the marker, so
// a crash mid-write leaves either the old or the new content, never a
// torn one. Returns false with ec set when the marker could not publish.
bool publish_phase_marker(const fs::path &libs_dir, const std::string &content, std::error_code &ec)
{
    const fs::path temp = libs_dir / ".tb-swap-phase.tmp";
    const fs::path marker = libs_dir / ".tb-swap-phase";
    // O_EXCL|O_NOFOLLOW: a planted symlink at the temp path (locally or via
    // a zip entry) must never be followed and truncated. A stale temp from
    // a crashed publish is unlinked (the link itself, never its target)
    // and creation retried once.
    int fd = ::open(temp.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0644);
    if (fd < 0 && errno == EEXIST)
    {
        fs::remove(temp, ec);
        ec.clear();
        fd = ::open(temp.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0644);
    }
    if (fd < 0)
    {
        ec = std::error_code(errno != 0 ? errno : static_cast<int>(std::errc::io_error),
                             std::generic_category());
        return false;
    }
    bool written = true;
    int saved_errno = 0;
    for (size_t offset = 0; offset < content.size();)
    {
        const ssize_t n = ::write(fd, content.data() + offset, content.size() - offset);
        if (n <= 0)
        {
            written = false;
            saved_errno = n < 0 ? errno : static_cast<int>(std::errc::io_error);
            break;
        }
        offset += static_cast<size_t>(n);
    }
    if (written && ::fsync(fd) != 0)
    {
        written = false;
        saved_errno = errno;
    }
    if (::close(fd) != 0)
    {
        written = false;
        if (saved_errno == 0)
            saved_errno = errno;
    }
    if (!written)
    {
        std::error_code cleanup_ec;
        fs::remove(temp, cleanup_ec);
        ec = std::error_code(saved_errno != 0 ? saved_errno : static_cast<int>(std::errc::io_error),
                             std::generic_category());
        return false;
    }
    fs::rename(temp, marker, ec);
    if (ec)
    {
        std::error_code cleanup_ec;
        fs::remove(temp, cleanup_ec);
        return false;
    }
    return true;
}

// Reads the marker in a real library directory. Returns std::nullopt when
// no marker is present; an empty string when a marker path exists but is
// not a readable regular file (callers treat that as unrecognized).
std::optional<std::string> read_phase_marker(const fs::path &libs_dir)
{
    if (!is_real_directory(libs_dir))
        return std::nullopt;
    const int dir_fd = ::open(libs_dir.c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (dir_fd < 0)
        return std::string{};
    // openat relative to the checked directory with O_NOFOLLOW, then fstat
    // the opened fd: no check-then-open window for a swapped-in symlink,
    // and the read is capped (valid markers are at most 66 bytes).
    const int fd = ::openat(dir_fd, ".tb-swap-phase", O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0)
    {
        const int open_errno = errno;
        ::close(dir_fd);
        if (open_errno == ENOENT)
            return std::nullopt;
        return std::string{};
    }
    struct stat st {};
    std::string content;
    bool readable = ::fstat(fd, &st) == 0 && S_ISREG(st.st_mode);
    if (readable)
    {
        char buf[129];
        const ssize_t n = ::read(fd, buf, sizeof(buf));
        if (n < 0 || n == static_cast<ssize_t>(sizeof(buf)))
            readable = false;
        else
            content.assign(buf, static_cast<size_t>(n));
    }
    ::close(fd);
    ::close(dir_fd);
    if (!readable)
        return std::string{};
    while (!content.empty() &&
           (content.back() == '\n' || content.back() == '\r' || content.back() == ' '))
        content.pop_back();
    return content;
}

std::string compute_sha256(const std::string &filepath);

// Moves the stale backup out of the rollback-trusted .old slot into the
// aside slot (parent-write rename, so even a read-only tree moves), then
// discards it. The aside slot is never read by rollback or heal and has
// no fatal-clear lifecycle, unlike the stage slot. Returns true when the
// backup slot is absent afterwards.
bool vacate_macos_backup_aside(const fs::path &backup, const fs::path &aside)
{
    std::error_code clear_ec;
    fs::remove_all(aside, clear_ec);
    if (clear_ec)
    {
        log_message("Failed to clear the stale aside macOS CLI libraries at " +
                        aside.string() + ": " + clear_ec.message(),
                    LogLevel::ERR);
    }
    if (!path_present(backup))
        return true;
    std::error_code rename_ec;
    fs::rename(backup, aside, rename_ec);
    if (!rename_ec)
    {
        std::error_code discard_ec;
        fs::remove_all(aside, discard_ec);
        if (discard_ec)
        {
            log_message("Failed to remove the stale aside macOS CLI libraries at " +
                            aside.string() + ": " + discard_ec.message(),
                        LogLevel::ERR);
        }
        return true;
    }
    log_message("Failed to move the stale macOS CLI library backup aside to " +
                    aside.string() + ": " + rename_ec.message(),
                LogLevel::ERR);
    std::error_code remove_ec;
    fs::remove_all(backup, remove_ec);
    if (remove_ec)
    {
        log_message("Failed to remove the stale macOS CLI library backup at " +
                        backup.string() + ": " + remove_ec.message(),
                    LogLevel::ERR);
        return false;
    }
    return true;
}

// Entry reconciliation for a crashed previous attempt, shared by both
// update entries and by rollback's U/L handling: a marker in the live
// directory means the swap it describes already happened; the binary
// hash in a U/L marker discriminates whether the binary replacement also
// happened. Failures throw with the marker kept, so a retry reconciles
// again instead of toggling blindly. Callers that own a temp extraction
// directory clean it up around this call.
void reconcile_macos_phase_marker(const fs::path &target, const fs::path &backup, const fs::path &stage,
                                  const fs::path &aside, const std::string &current_binary,
                                  const std::string &old_binary)
{
    if (!is_real_directory(target))
        return;
    const auto marker = read_phase_marker(target);
    if (!marker)
        return;
    const fs::path marker_path = target / ".tb-swap-phase";
    auto fail = [](const std::string &message) {
        throw std::runtime_error(message);
    };
    auto remove_marker_err_only = [](const fs::path &libs_dir) {
        std::error_code ec;
        fs::remove(libs_dir / ".tb-swap-phase", ec);
        if (ec)
        {
            log_message("Failed to remove the macOS CLI library phase marker at " +
                            (libs_dir / ".tb-swap-phase").string() + ": " + ec.message(),
                        LogLevel::ERR);
        }
    };
    const std::string &content = *marker;
    if (!content.empty() && content[0] == 'C')
    {
        remove_marker_err_only(target);
        return;
    }
    std::error_code old_ec;
    const auto old_status = fs::status(old_binary, old_ec);
    if (old_ec && old_ec != std::errc::no_such_file_or_directory)
        fail("Failed to reconcile an interrupted macOS update: " + old_ec.message());
    const bool old_present = !old_ec && old_status.type() != fs::file_type::not_found;
    if (content == "R")
    {
        if (!old_present)
        {
            remove_marker_err_only(target);
            return;
        }
        if (path_present(backup))
        {
            std::error_code ec;
            const auto backup_status = fs::symlink_status(backup, ec);
            if (!fs::is_directory(backup_status))
            {
                if (!ec)
                    ec = std::make_error_code(std::errc::not_a_directory);
                fail("Failed to restore macOS CLI libraries after an interrupted update: " + ec.message());
            }
            std::error_code swap_ec;
            if (!swap_macos_library_dirs(target, backup, swap_ec))
                fail("Failed to restore macOS CLI libraries after an interrupted update: " + swap_ec.message());
        }
        else
        {
            std::error_code ec;
            fs::rename(target, backup, ec);
            if (ec)
                fail("Failed to restore macOS CLI libraries after an interrupted update: " + ec.message());
        }
        remove_marker_err_only(backup);
        return;
    }
    if (!content.empty() && (content[0] == 'U' || content[0] == 'L'))
    {
        const bool is_update = content[0] == 'U';
        const bool coded = is_update ? (content.size() == 66 && (content[65] == 's' || content[65] == 'm'))
                                     : (content.size() == 65);
        const std::string hash = coded ? content.substr(1, 64) : std::string{};
        const char branch = is_update && coded ? content[65] : 'm';
        const std::string current_hash = compute_sha256(current_binary);
        if (coded && !current_hash.empty() && hash == current_hash)
        {
            // Pre-binary crash: undo the library swap/move-back. A libless
            // marker holds no swapped state, so only the marker is removed.
            if (is_update && branch == 's')
            {
                if (!is_real_directory(stage))
                    fail("Failed to reconcile an interrupted macOS update: staged libraries are missing");
                std::error_code swap_ec;
                if (!swap_macos_library_dirs(stage, target, swap_ec))
                    fail("Failed to reconcile an interrupted macOS update: " + swap_ec.message());
                remove_marker_err_only(stage);
            }
            else if (is_update)
            {
                std::error_code ec;
                fs::rename(target, stage, ec);
                if (ec)
                    fail("Failed to reconcile an interrupted macOS update: " + ec.message());
                remove_marker_err_only(stage);
            }
            else
            {
                remove_marker_err_only(target);
            }
            return;
        }
        const std::string old_hash = (old_present && fs::is_regular_file(old_status))
                                         ? compute_sha256(old_binary)
                                         : std::string{};
        if (coded && !old_hash.empty() && hash == old_hash)
        {
            // Post-binary crash. A C marker in the backup means the commit
            // exchange already landed the paired set there; only the live
            // marker is stale.
            if (is_real_directory(backup))
            {
                if (const auto backup_marker = read_phase_marker(backup);
                    backup_marker && *backup_marker == "C" + old_hash)
                {
                    std::error_code ec;
                    if (!publish_phase_marker(target, "C" + old_hash, ec))
                        fail("Failed to reconcile an interrupted macOS update: " + ec.message());
                    return;
                }
            }
            if (is_update && branch == 's' && !path_present(stage) && is_real_directory(backup))
            {
                // The commit exchange already landed the paired set in
                // .old (its stage C-plant may have failed ERR-only); treat
                // the state as committed instead of wedging on the stage.
                std::error_code ec;
                if (!publish_phase_marker(target, "C" + old_hash, ec))
                    fail("Failed to reconcile an interrupted macOS update: " + ec.message());
                return;
            }
            if (is_update && branch == 's' && !is_real_directory(stage))
                fail("Failed to reconcile an interrupted macOS update: staged libraries are missing or not a directory");
            if (!vacate_macos_backup_aside(backup, aside))
                fail("Failed to reconcile an interrupted macOS update: stale library backup could not be vacated");
            if (is_update && branch == 's' && path_present(stage))
            {
                std::error_code ec;
                fs::rename(stage, backup, ec);
                if (ec)
                    fail("Failed to reconcile an interrupted macOS update: " + ec.message());
            }
            else if (is_update)
            {
                std::error_code ec;
                fs::create_directories(backup, ec);
                if (ec && !is_real_directory(backup))
                    fail("Failed to reconcile an interrupted macOS update: " + ec.message());
            }
            std::error_code ec;
            fs::remove(marker_path, ec);
            if (ec)
                fail("Failed to reconcile an interrupted macOS update: " + ec.message());
            return;
        }
        fail("Failed to reconcile an interrupted macOS update: phase marker does not match the current or previous binary");
    }
    fail("Failed to reconcile an interrupted macOS update: unrecognized phase marker");
}
#endif

std::string escape_batch_path(const std::string &path)
{
    std::string escaped;
    escaped.reserve(path.size() * 2);
    for (char c : path)
    {
        if (c == '"')
            escaped += "\"\"";
        else if (c == '%')
            escaped += "%%";
        else
            escaped += c;
    }
    return escaped;
}

std::string escape_shell_arg(const std::string &arg)
{
    std::string escaped;
    escaped.reserve(arg.size() + 2);
#ifdef _WIN32
    escaped += "\"";
    for (char c : arg)
    {
        if (c == '"')
            escaped += "\"\"";
        else
            escaped += c;
    }
    escaped += "\"";
#else
    escaped += "'";
    for (char c : arg)
    {
        if (c == '\'')
            escaped += "'\\''";
        else
            escaped += c;
    }
    escaped += "'";
#endif
    return escaped;
}

std::string compute_sha256(const std::string &filepath)
{
    std::ifstream file(filepath, std::ios::binary);
    if (!file)
    {
        log_message("SHA-256: failed to open file: " + filepath, LogLevel::WARNING);
        return "";
    }

    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    if (!ctx)
    {
        log_message("SHA-256: failed to create EVP context", LogLevel::WARNING);
        return "";
    }

    if (EVP_DigestInit_ex(ctx, EVP_sha256(), nullptr) != 1)
    {
        EVP_MD_CTX_free(ctx);
        log_message("SHA-256: EVP_DigestInit_ex failed", LogLevel::WARNING);
        return "";
    }

    char buf[8192];
    while (file.read(buf, sizeof(buf)))
    {
        if (EVP_DigestUpdate(ctx, buf, static_cast<size_t>(file.gcount())) != 1)
        {
            EVP_MD_CTX_free(ctx);
            log_message("SHA-256: EVP_DigestUpdate failed", LogLevel::WARNING);
            return "";
        }
    }
    if (file.gcount() > 0)
    {
        if (EVP_DigestUpdate(ctx, buf, static_cast<size_t>(file.gcount())) != 1)
        {
            EVP_MD_CTX_free(ctx);
            log_message("SHA-256: EVP_DigestUpdate (tail) failed", LogLevel::WARNING);
            return "";
        }
    }

    unsigned char digest[EVP_MAX_MD_SIZE];
    unsigned int digest_len = 0;
    if (EVP_DigestFinal_ex(ctx, digest, &digest_len) != 1)
    {
        EVP_MD_CTX_free(ctx);
        log_message("SHA-256: EVP_DigestFinal_ex failed", LogLevel::WARNING);
        return "";
    }
    EVP_MD_CTX_free(ctx);

    std::string hash;
    hash.reserve(digest_len * 2);
    for (unsigned int i = 0; i < digest_len; ++i)
    {
        char hex[3];
        std::snprintf(hex, sizeof(hex), "%02x", digest[i]);
        hash += hex;
    }
    return hash;
}

} // anonymous namespace

std::string macos_update_phase_marker(const std::string &current_binary_path, bool swap_branch)
{
    return "U" + compute_sha256(current_binary_path) + (swap_branch ? "s" : "m");
}

namespace
{

nlohmann::json fetch_release_json(const std::vector<std::string> &extra_args = {})
{
    std::string url = "https://api.github.com/repos/cantalupo555/torrent-builder/releases/latest";

    std::string response;
    try
    {
        std::vector<std::string> args = {"-H", "Accept: application/vnd.github+json"};
        if (const char *tok = std::getenv("GITHUB_TOKEN"))
        {
            if (tok[0] != '\0')
            {
                args.push_back("-H");
                args.push_back(std::string("Authorization: Bearer ") + tok);
                log_message("Using GITHUB_TOKEN for authenticated API request", LogLevel::INFO);
            }
        }
        for (const auto &a : extra_args)
            args.push_back(a);
        response = Updater::execute_curl(url, args);
    }
    catch (const std::exception &e)
    {
        if (std::string(e.what()).find("rate limit") != std::string::npos)
        {
            throw std::runtime_error("GitHub API rate limit exceeded. Try again later or set GITHUB_TOKEN env variable.");
        }
        throw std::runtime_error(std::string("Failed to fetch release info: ") + e.what());
    }

    nlohmann::json j;
    try
    {
        j = nlohmann::json::parse(response);
    }
    catch (const nlohmann::json::parse_error &)
    {
        throw std::runtime_error("Failed to parse GitHub API response");
    }

    if (j.contains("message") && !j.contains("tag_name"))
    {
        std::string msg = j["message"].get<std::string>();
        if (msg.find("rate limit") != std::string::npos)
        {
            throw std::runtime_error("GitHub API rate limit exceeded. Try again later.");
        }
        throw std::runtime_error("GitHub API error: " + msg);
    }

    return j;
}

bool ends_with(const std::string &str, const std::string &suffix)
{
    if (suffix.size() > str.size())
        return false;
    return str.compare(str.size() - suffix.size(), suffix.size(), suffix) == 0;
}
}

void Updater::set_curl_executor_for_testing(CurlExecutor executor)
{
    g_curl_executor = std::move(executor);
}

void Updater::set_file_downloader_for_testing(FileDownloader downloader)
{
    g_file_downloader = std::move(downloader);
}

void Updater::set_exe_path_provider_for_testing(ExePathProvider provider)
{
    g_exe_path_provider = std::move(provider);
}

void Updater::set_current_version_for_testing(const std::string &version)
{
    g_current_version_override = version;
}

void Updater::set_binary_validator_for_testing(BinaryValidator validator)
{
    g_binary_validator = std::move(validator);
}

void Updater::set_update_check_state_path_for_testing(std::optional<std::string> path)
{
    g_state_path_override = std::move(path);
}

void Updater::reset_test_overrides()
{
    g_curl_executor = nullptr;
    g_file_downloader = nullptr;
    g_exe_path_provider = nullptr;
    g_binary_validator = nullptr;
    g_current_version_override.clear();
    g_curl_path_cache.reset();
    g_state_path_override.reset();
}

PlatformInfo Updater::get_platform_info()
{
    PlatformInfo info;
#if defined(_WIN32)
    info.os = "windows";
#elif defined(__APPLE__)
    info.os = "macos";
#elif defined(__linux__)
    info.os = "linux";
#else
    info.os = "unknown";
#endif

#if defined(__x86_64__) || defined(_M_X64)
    info.arch = "amd64";
#elif defined(__aarch64__) || defined(_M_ARM64)
    info.arch = "arm64";
#else
    info.arch = "unknown";
#endif
    return info;
}

std::string Updater::get_current_version()
{
    if (!g_current_version_override.empty())
        return g_current_version_override;
    return TORRENT_BUILDER_VERSION;
}

std::string Updater::get_exe_path()
{
    if (g_exe_path_provider)
        return g_exe_path_provider();

    try
    {
#ifdef _WIN32
        std::array<char, 4096> buf;
        DWORD len = GetModuleFileNameA(NULL, buf.data(), static_cast<DWORD>(buf.size()));
        if (len > 0 && len < buf.size())
        {
            return std::string(buf.data(), len);
        }
#elif defined(__linux__)
        return fs::canonical("/proc/self/exe").string();
#elif defined(__APPLE__)
        std::array<char, 4096> buf;
        uint32_t size = static_cast<uint32_t>(buf.size());
        std::string result;
        if (_NSGetExecutablePath(buf.data(), &size) == 0)
        {
            result = std::string(buf.data());
        }
        else if (size > static_cast<uint32_t>(buf.size()))
        {
            std::vector<char> big_buf(size);
            if (_NSGetExecutablePath(big_buf.data(), &size) == 0)
            {
                result = std::string(big_buf.data());
            }
        }
        if (!result.empty())
        {
            std::error_code ec;
            fs::path canonical_path = fs::canonical(result, ec);
            if (!ec)
                return canonical_path.string();
            return result;
        }
#endif
    }
    catch (const fs::filesystem_error &)
    {
    }

#ifdef __linux__
    std::array<char, 4096> buf;
    ssize_t len = readlink("/proc/self/exe", buf.data(), buf.size());
    if (len > 0)
        return std::string(buf.data(), static_cast<size_t>(len));
#endif

    return "torrent_builder";
}

std::string Updater::find_curl_executable()
{
    if (g_curl_path_cache.has_value())
        return *g_curl_path_cache;

    auto check = [](const std::string &path) -> bool
    {
        return fs::exists(path);
    };

#ifdef _WIN32
    std::vector<std::string> candidates = {
        "C:\\Windows\\System32\\curl.exe",
        "C:\\Windows\\SysWOW64\\curl.exe"};
    const char *path_env = std::getenv("PATH");
    if (path_env)
    {
        std::istringstream iss(path_env);
        std::string dir;
        while (std::getline(iss, dir, ';'))
        {
            candidates.push_back(dir + "\\curl.exe");
        }
    }
#else
    std::vector<std::string> candidates = {
        "/usr/bin/curl",
        "/usr/local/bin/curl",
        "/opt/homebrew/bin/curl"};
    const char *path_env = std::getenv("PATH");
    if (path_env)
    {
        std::istringstream iss(path_env);
        std::string dir;
        while (std::getline(iss, dir, ':'))
        {
            candidates.push_back(dir + "/curl");
        }
    }
#endif

    for (const auto &c : candidates)
    {
        if (check(c))
        {
            g_curl_path_cache = c;
            return c;
        }
    }

    log_message("curl not found in common paths, falling back to PATH lookup", LogLevel::WARNING);
    g_curl_path_cache = "curl";
    return "curl";
}

bool Updater::is_safe_url(const std::string &url)
{
    if (url.size() < 9 || url.substr(0, 8) != "https://")
        return false;

    static const std::string safe_chars =
        "abcdefghijklmnopqrstuvwxyz"
        "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        "0123456789"
        ":/.-_~?=%+@&";
    if (url.find_first_not_of(safe_chars) != std::string::npos)
        return false;

    for (size_t i = 0; i < url.size(); ++i)
    {
        if (url[i] != '%')
            continue;
        if (i + 2 >= url.size())
            return false;
        if (!std::isxdigit(static_cast<unsigned char>(url[i + 1])) ||
            !std::isxdigit(static_cast<unsigned char>(url[i + 2])))
            return false;
        i += 2;
    }

    return true;
}

bool Updater::is_valid_binary(const std::string &filepath)
{
    if (g_binary_validator)
        return g_binary_validator(filepath);

    std::ifstream file(filepath, std::ios::binary);
    if (!file)
        return false;

    char magic[4] = {};
    if (!file.read(magic, 4))
        return false;

    if (magic[0] == 0x7f && magic[1] == 'E' && magic[2] == 'L' && magic[3] == 'F')
        return true;

    if (magic[0] == 'M' && magic[1] == 'Z')
        return true;

#ifdef __APPLE__
    static constexpr unsigned char ZIP_MAGIC[] = {0x50, 0x4b, 0x03, 0x04};
    if (memcmp(magic, ZIP_MAGIC, 4) == 0)
        return true;
#endif

    uint32_t m = static_cast<unsigned char>(magic[0])
        | (static_cast<unsigned char>(magic[1]) << 8)
        | (static_cast<unsigned char>(magic[2]) << 16)
        | (static_cast<unsigned char>(magic[3]) << 24);
    if (m == 0xfeedface || m == 0xcefaedfe
        || m == 0xfeedfacf || m == 0xcffaedfe)
        return true;

    return false;
}

std::string Updater::build_script_launch_cmd()
{
    return "cmd /c start \"\" /b \"%TB_LAUNCH_SCRIPT%\"";
}

std::string Updater::execute_curl(const std::string &url, const std::vector<std::string> &extra_args)
{
    if (g_curl_executor)
        return g_curl_executor(url, extra_args);

    if (!is_safe_url(url))
    {
        log_message("Rejected unsafe URL: " + url, LogLevel::ERR);
        throw std::runtime_error("Unsafe URL rejected: " + url);
    }

    std::string curl_path = find_curl_executable();
    std::string cmd = escape_shell_arg(curl_path) + " -s -S -L --connect-timeout 30 --max-time 300 --proto =https";

    for (const auto &arg : extra_args)
    {
        cmd += " " + escape_shell_arg(arg);
    }

    cmd += " " + escape_shell_arg(url);

#ifdef _WIN32
    cmd += " 2>NUL";
#endif

    log_message("Executing curl request to: " + url, LogLevel::INFO);

    std::array<char, 4096> buffer;
    std::string output;
    FILE *pipe =
#ifdef _WIN32
        _popen(cmd.c_str(), "r");
#else
        popen(cmd.c_str(), "r");
#endif

    if (!pipe)
    {
        log_message("Failed to execute curl for URL: " + url, LogLevel::ERR);
        throw std::runtime_error("Failed to execute curl");
    }

    while (fgets(buffer.data(), static_cast<int>(buffer.size()), pipe) != nullptr)
    {
        output += buffer.data();
    }

#ifdef _WIN32
    int status = _pclose(pipe);
#else
    int status = pclose(pipe);
#endif

    if (status != 0)
    {
        log_message("curl request failed with status " + std::to_string(status) + " for URL: " + url, LogLevel::ERR);
        throw std::runtime_error("curl request failed with status " + std::to_string(status) + " for URL: " + url);
    }

    return output;
}

UpdateInfo Updater::fetch_latest_release()
{
    return fetch_latest_release(30, 300);
}

UpdateInfo Updater::fetch_latest_release(int connect_timeout_s, int max_time_s)
{
    std::vector<std::string> timeout_args = {
        "--connect-timeout", std::to_string(connect_timeout_s),
        "--max-time", std::to_string(max_time_s)};
    nlohmann::json j = fetch_release_json(timeout_args);

    UpdateInfo info;
    info.version = j.value("tag_name", "");
    if (!info.version.empty() && (info.version[0] == 'v' || info.version[0] == 'V'))
    {
        info.version = info.version.substr(1);
    }

    info.changelog = j.value("body", "");
    info.release_json = j;

    return info;
}

UpdateCheckResult Updater::check_for_update(int connect_timeout_s, int max_time_s)
{
    UpdateCheckResult result;
    try
    {
        auto latest = fetch_latest_release(connect_timeout_s, max_time_s);
        result.fetch_succeeded = true;

        if (latest.version.empty())
            return result;

        std::string current = get_current_version();
        bool is_dev = (current == "dev" ||
                       (current.size() >= 5 && current.compare(0, 5, "dev (") == 0));

        if (is_dev || utils::compare_versions(current, latest.version) < 0)
            result.info = latest;
    }
    catch (const std::exception &e)
    {
        log_message(std::string("Startup update check failed: ") + e.what(), LogLevel::WARNING);
    }
    return result;
}

std::string Updater::get_update_check_state_path()
{
    if (g_state_path_override.has_value())
        return *g_state_path_override;

    fs::path dir;

#ifdef _WIN32
    if (const char *local = std::getenv("LOCALAPPDATA"))
    {
        if (local[0] != '\0')
            dir = fs::path(local) / "torrent-builder";
    }
#elif defined(__APPLE__)
    if (const char *home = std::getenv("HOME"))
    {
        if (home[0] != '\0')
            dir = fs::path(home) / "Library" / "Application Support" / "torrent-builder";
    }
#else
    if (const char *xdg = std::getenv("XDG_CONFIG_HOME"))
    {
        if (xdg[0] != '\0' && xdg[0] == '/')
            dir = fs::path(xdg) / "torrent-builder";
    }
    if (dir.empty())
    {
        if (const char *home = std::getenv("HOME"))
        {
            if (home[0] != '\0')
                dir = fs::path(home) / ".config" / "torrent-builder";
        }
    }
#endif

    if (dir.empty())
        return {};

    return (dir / "update_check.state").string();
}

bool Updater::should_check_for_updates(int interval_h)
{
    std::string path = get_update_check_state_path();
    if (path.empty())
        return true;

    long long last_check = 0;
    {
        std::ifstream in(path);
        if (in)
        {
            std::string key;
            while (in >> key)
            {
                if (key.rfind("last_check=", 0) == 0)
                {
                    try
                    {
                        last_check = std::stoll(key.substr(strlen("last_check=")));
                    }
                    catch (...)
                    {
                        last_check = 0;
                    }
                    break;
                }
            }
        }
    }

    long long now = static_cast<long long>(std::time(nullptr));
    long long interval_s = static_cast<long long>(interval_h) * 3600;
    return (now - last_check) >= interval_s;
}

void Updater::record_update_check()
{
    std::string path = get_update_check_state_path();
    if (path.empty())
        return;

    fs::path p(path);
    std::error_code ec;
    fs::create_directories(p.parent_path(), ec);

    // Clean up stale temp files from a previous process that was killed
    // between creating the temp and the rename.
    for (const auto &entry : fs::directory_iterator(p.parent_path(), ec))
    {
        auto name = entry.path().filename().string();
        if (name.starts_with("update_check.state.tmp"))
        {
            std::error_code rm_ec;
            fs::remove(entry.path(), rm_ec);
        }
    }

    std::random_device rd;
    fs::path tmp = p.parent_path() / ("update_check.state.tmp." + std::to_string(rd()));
    {
        std::ofstream out(tmp, std::ios::trunc);
        if (!out)
        {
            log_message("Could not write update-check state file: " + path, LogLevel::WARNING);
            return;
        }
        out << "last_check=" << static_cast<long long>(std::time(nullptr)) << "\n";
    }

    fs::rename(tmp, p, ec);
    if (ec)
    {
        log_message("Could not finalize update-check state file: " + ec.message(), LogLevel::WARNING);
        std::error_code rm_ec;
        fs::remove(tmp, rm_ec);
    }
}

std::optional<std::string> Updater::find_matching_asset(const std::string &release_json, const PlatformInfo &platform)
{
    nlohmann::json j;
    try
    {
        j = nlohmann::json::parse(release_json);
    }
    catch (const nlohmann::json::parse_error &)
    {
        return std::nullopt;
    }

    return find_matching_asset_from_json(j, platform);
}

std::optional<std::string> Updater::find_matching_asset_from_json(const nlohmann::json &j, const PlatformInfo &platform)
{
    if (!j.contains("assets") || !j["assets"].is_array())
    {
        return std::nullopt;
    }

    std::string suffix = "_" + platform.os + "_" + platform.arch;
    if (platform.os == "windows")
        suffix += ".exe";
    else if (platform.os == "macos")
        suffix += ".zip";

    for (const auto &asset : j["assets"])
    {
        std::string name = asset.value("name", "");
        if (ends_with(name, suffix))
        {
            std::string url = asset.value("browser_download_url", "");
            if (!url.empty())
                return url;
        }
    }

    return std::nullopt;
}

int64_t Updater::get_asset_size(const nlohmann::json &release_json, const std::string &asset_url)
{
    if (!release_json.contains("assets") || !release_json["assets"].is_array())
        return 0;

    for (const auto &asset : release_json["assets"])
    {
        if (asset.value("browser_download_url", "") == asset_url)
        {
            return asset.value("size", int64_t(0));
        }
    }
    return 0;
}

std::optional<std::string> Updater::fetch_checksums()
{
    nlohmann::json j = fetch_release_json();
    return fetch_checksums(j);
}

std::optional<std::string> Updater::fetch_checksums(const nlohmann::json &release_json)
{
    if (!release_json.contains("assets") || !release_json["assets"].is_array())
    {
        return std::nullopt;
    }

    for (const auto &asset : release_json["assets"])
    {
        std::string name = asset.value("name", "");
        if (name == "checksums.txt")
        {
            std::string download_url = asset.value("browser_download_url", "");
            if (download_url.empty())
                return std::nullopt;

            try
            {
                return execute_curl(download_url);
            }
            catch (const std::exception &e)
            {
                log_message(std::string("Failed to fetch checksums: ") + e.what(), LogLevel::WARNING);
                return std::nullopt;
            }
        }
    }

    return std::nullopt;
}

std::optional<std::string> Updater::lookup_checksum(const std::string &checksums_content, const std::string &asset_name)
{
    std::istringstream stream(checksums_content);
    std::string line;
    while (std::getline(stream, line))
    {
        auto space_pos = line.find(' ');
        if (space_pos == std::string::npos)
            continue;

        std::string hash = line.substr(0, space_pos);
        std::string name = line.substr(space_pos + 1);
        if (!name.empty() && name[0] == '*')
            name.erase(0, 1);
        name.erase(0, name.find_first_not_of(" \t"));
        name.erase(name.find_last_not_of(" \t\r\n") + 1);

        if (name == asset_name)
        {
            std::transform(hash.begin(), hash.end(), hash.begin(),
                           [](unsigned char c) { return std::tolower(c); });
            return hash;
        }
    }
    return std::nullopt;
}

bool Updater::download_asset(const std::string &url, const std::string &dest_path, int64_t expected_size)
{
    if (g_file_downloader)
        return g_file_downloader(url, dest_path, expected_size);

    if (!is_safe_url(url))
    {
        log_message("Rejected unsafe download URL: " + url, LogLevel::ERR);
        return false;
    }

    std::string curl_path = find_curl_executable();
    std::string cmd = escape_shell_arg(curl_path) + " -s -S -L --fail --connect-timeout 30 --max-time 300 --proto =https -o " + escape_shell_arg(dest_path);

    if (expected_size > 0)
    {
        cmd += " --max-filesize " + std::to_string(expected_size + 1024 * 1024);
    }

    cmd += " " + escape_shell_arg(url);

#ifdef _WIN32
    cmd += " 2>NUL";
#endif

    log_message("Downloading asset from: " + url + " to: " + dest_path, LogLevel::INFO);

    int status = std::system(cmd.c_str());
    if (status != 0)
    {
        log_message("Download failed with status " + std::to_string(status) + " for URL: " + url, LogLevel::ERR);
        return false;
    }

    return verify_downloaded_file(dest_path, expected_size);
}

bool Updater::verify_downloaded_file(const std::string &path, int64_t expected_size)
{
    std::error_code ec;
    auto size = fs::file_size(path, ec);
    if (ec)
    {
        log_message("Downloaded file is missing or inaccessible: " + path + " (" + ec.message() + ")", LogLevel::ERR);
        return false;
    }
    if (size == 0)
    {
        log_message("Downloaded file is empty: " + path, LogLevel::ERR);
        return false;
    }

    if (expected_size > 0 && static_cast<int64_t>(size) != expected_size)
    {
        log_message("Downloaded file size mismatch: expected " + std::to_string(expected_size) +
                        " got " + std::to_string(size),
                    LogLevel::ERR);
        return false;
    }

    return true;
}

bool Updater::verify_checksum(const std::string &filepath, const std::string &expected_hash)
{
    std::string actual = compute_sha256(filepath);
    if (actual.empty())
    {
        log_message("Could not compute SHA-256 for: " + filepath, LogLevel::WARNING);
        return false;
    }

    std::string expected = expected_hash;
    std::transform(expected.begin(), expected.end(), expected.begin(),
                   [](unsigned char c) { return std::tolower(c); });

    if (actual != expected)
    {
        log_message("Checksum mismatch for " + filepath + ": expected " + expected + " got " + actual, LogLevel::ERR);
        return false;
    }

    log_message("Checksum verified for: " + filepath, LogLevel::INFO);
    return true;
}

std::string Updater::get_old_binary_path(const std::string &current_path)
{
    return current_path + ".old";
}

bool Updater::make_executable(const std::string &path)
{
#ifndef _WIN32
    try
    {
        fs::permissions(path, fs::perms::owner_all | fs::perms::group_read | fs::perms::group_exec | fs::perms::others_read | fs::perms::others_exec, fs::perm_options::replace);
        return true;
    }
    catch (const fs::filesystem_error &)
    {
        return false;
    }
#else
    return true;
#endif
}

bool Updater::extract_macos_zip(const std::string &zip_path, const std::string &dest_dir)
{
    std::string cmd = "unzip -o " + escape_shell_arg(zip_path) + " -d " + escape_shell_arg(dest_dir) + " 2>/dev/null";
    int status = std::system(cmd.c_str());
    if (status != 0)
    {
        return false;
    }

    fs::path extracted = fs::path(dest_dir) / "torrent_builder";
    // The entry must be a regular file: a directory, FIFO, or symlink entry
    // would otherwise be renamed into place as the executable. symlink_status
    // does not follow links, so a self-referential entry cannot throw here.
    std::error_code status_ec;
    const auto extracted_status = fs::symlink_status(extracted, status_ec);
    if (status_ec || !fs::is_regular_file(extracted_status))
    {
        return false;
    }

    return make_executable(extracted.string());
}

UpdateResult Updater::perform_update(const std::string &new_binary_path, const std::string &current_binary_path)
{
    log_message("Starting update: replacing " + current_binary_path + " with " + new_binary_path, LogLevel::INFO);
    std::string old_path = get_old_binary_path(current_binary_path);
    std::string new_path = new_binary_path;

#ifdef __APPLE__
    fs::path macos_libs_target;
    fs::path macos_libs_backup;
    fs::path macos_libs_stage;
    fs::path macos_libs_trash;
    fs::path macos_libs_aside;
    bool macos_libs_swapped = false;
#endif

    if (!fs::exists(new_path))
    {
        throw std::runtime_error("New binary not found: " + new_path);
    }

    // old_path is replaced by the binary-backup rename below (Windows
    // removes it first in its own branch; POSIX rename replaces a
    // regular-file destination atomically), not here: a malformed update
    // must fail validation with the previous rollback binary intact.
    auto rollback_macos_libs = [&]() -> std::string {
#ifdef __APPLE__
        if (!macos_libs_swapped)
            return {};
        std::error_code ec;
        std::string restore_error;
        if (path_present(macos_libs_stage))
        {
            std::error_code swap_ec;
            if (!swap_macos_library_dirs(macos_libs_stage, macos_libs_target, swap_ec))
            {
                restore_error = swap_ec.message();
                log_message("Failed to restore macOS CLI libraries from " + macos_libs_stage.string() +
                                ": " + restore_error,
                            LogLevel::ERR);
            }
            else
            {
                std::error_code remove_ec;
                fs::remove_all(macos_libs_stage, remove_ec);
                if (remove_ec)
                {
                    restore_error = remove_ec.message();
                    log_message("Failed to remove the new macOS CLI libraries at " + macos_libs_stage.string() +
                                    ": " + restore_error,
                                LogLevel::ERR);
                }
            }
        }
        else
        {
            // Move the new set into the stage slot first so an interrupted
            // removal cannot leave a partial live tree with no marker.
            std::error_code rename_ec;
            fs::rename(macos_libs_target, macos_libs_stage, rename_ec);
            const fs::path &discard_path = rename_ec ? macos_libs_target : macos_libs_stage;
            fs::remove_all(discard_path, ec);
            if (ec)
            {
                restore_error = ec.message();
                log_message("Failed to remove the new macOS CLI libraries at " + discard_path.string() +
                                ": " + restore_error,
                            LogLevel::ERR);
            }
        }
        macos_libs_swapped = false;
        return restore_error;
#else
        return {};
#endif
    };

    auto append_lib_restore_error = [](std::string message, const std::string &error) {
        if (!error.empty())
        {
            message += " (the previous macOS libraries could not be restored: " + error + ")";
        }
        return message;
    };

    auto cleanup_macos_temp = [&]() {
#ifdef __APPLE__
        try
        {
            fs::path td = fs::path(current_binary_path).parent_path() / ".torrent_builder_update";
            if (fs::exists(td))
                fs::remove_all(td);
        }
        catch (const fs::filesystem_error &e)
        {
            log_message("Failed to remove the macOS update directory: " + std::string(e.what()), LogLevel::WARNING);
        }
#endif
    };

    // Moves the stale backup out of the rollback-trusted .old slot; see
    // vacate_macos_backup_aside. ERR-only: callers run after the binary
    // replacement already succeeded.
#ifdef __APPLE__
    auto vacate_backup_aside = [&]() -> bool {
        return vacate_macos_backup_aside(macos_libs_backup, macos_libs_aside);
    };

#endif

    // Records the committed pairing in the live directory after the
    // post-binary commit establishes it. ERR-only: the update has already
    // succeeded, and an unrecorded marker is reconciled on entry instead.
#ifdef __APPLE__
    auto publish_committed_phase = [&]() {
        const std::string hash = compute_sha256(old_path);
        std::error_code ec;
        if (hash.size() != 64)
            ec = std::make_error_code(std::errc::io_error);
        if (hash.size() != 64 || !publish_phase_marker(macos_libs_target, "C" + hash, ec))
        {
            log_message("Failed to record the committed macOS CLI library phase at " +
                            (macos_libs_target / ".tb-swap-phase").string() + ": " + ec.message(),
                        LogLevel::ERR);
        }
    };

#endif

    // Plants the committed phase in the staged set before the commit
    // exchange, so a crash between the exchange and the live C publish is
    // recognized on entry by the C marker already sitting in .old.
    // ERR-only: the update has already succeeded.
#ifdef __APPLE__
    auto publish_stage_committed_phase = [&]() -> bool {
        const std::string hash = compute_sha256(old_path);
        std::error_code ec;
        if (hash.size() != 64)
            ec = std::make_error_code(std::errc::io_error);
        if (hash.size() != 64 || !publish_phase_marker(macos_libs_stage, "C" + hash, ec))
        {
            log_message("Failed to record the committed macOS CLI library phase at " +
                            (macos_libs_stage / ".tb-swap-phase").string() + ": " + ec.message(),
                        LogLevel::ERR);
            return false;
        }
        return true;
    };

#endif

    // Entry reconciliation for a crashed previous attempt, called before
    // heal and before any stage clear in both update branches. Failures
    // clean the extraction temp and throw with the marker kept, so a
    // retry reconciles again instead of toggling blindly.
#ifdef __APPLE__
    auto reconcile_phase_marker = [&]() {
        try
        {
            reconcile_macos_phase_marker(macos_libs_target, macos_libs_backup, macos_libs_stage,
                                         macos_libs_aside, current_binary_path, old_path);
        }
        catch (...)
        {
            cleanup_macos_temp();
            throw;
        }
    };

#endif

#ifdef __APPLE__
    if (new_path.size() >= 4 && new_path.compare(new_path.size() - 4, 4, ".zip") == 0)
    {
        fs::path install_dir = fs::path(current_binary_path).parent_path();
        macos_libs_target = install_dir / ".torrent_builder";
        macos_libs_backup = install_dir / ".torrent_builder.old";
        macos_libs_stage = install_dir / ".torrent_builder.stage";
        macos_libs_trash = install_dir / ".torrent_builder.trash";
        macos_libs_aside = install_dir / ".torrent_builder.aside";
        // A crashed previous attempt may have swapped the libraries without
        // finishing; reconcile that marker before heal, staging, or even
        // extraction-temp creation touches live, backup, or stage.
        reconcile_phase_marker();

        fs::path temp_dir = install_dir / ".torrent_builder_update";
        // A previous update may have been interrupted before its cleanup; an
        // empty extraction directory is required so stale dylibs can never be
        // mistaken for the ones bundled in this archive.
        std::error_code clear_ec;
        fs::remove_all(temp_dir, clear_ec);
        if (clear_ec)
        {
            cleanup_macos_temp();
            throw std::runtime_error("Failed to clear macOS update directory: " + clear_ec.message());
        }
        std::error_code create_ec;
        fs::create_directories(temp_dir, create_ec);
        if (create_ec)
        {
            cleanup_macos_temp();
            throw std::runtime_error("Failed to create macOS update directory: " + create_ec.message());
        }

        if (!extract_macos_zip(new_path, temp_dir.string()))
        {
            cleanup_macos_temp();
            throw std::runtime_error("Failed to extract macOS zip archive: " + new_path);
        }
        // An interrupted previous update may have moved the working libs to the
        // backup without installing the new set. Put them back before any
        // update replaces the backup, even if this zip has no bundled libs.
        if (!is_real_directory(macos_libs_target) && path_present(macos_libs_backup))
        {
            std::error_code heal_ec;
            const auto backup_status = fs::symlink_status(macos_libs_backup, heal_ec);
            if (!fs::is_directory(backup_status))
            {
                if (!heal_ec)
                    heal_ec = std::make_error_code(std::errc::not_a_directory);
                log_message("macOS CLI library backup is not a directory: " + macos_libs_backup.string(),
                            LogLevel::ERR);
                cleanup_macos_temp();
                throw std::runtime_error("Failed to restore macOS CLI libraries after an interrupted update: " +
                                         heal_ec.message());
            }
            fs::rename(macos_libs_backup, macos_libs_target, heal_ec);
            if (heal_ec)
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to restore macOS CLI libraries after an interrupted update: " +
                                         heal_ec.message());
            }
            log_message("Restored macOS CLI libraries after an interrupted update", LogLevel::WARNING);
        }

        // The self-update zip may carry its dylibs under .torrent_builder/lib;
        // install that folder next to the binary before replacing it. Older
        // zips do not have it and keep using the system or Homebrew libraries.
        // No @executable_path rpath is configured for the bundled set yet.
        // The swap
        // holds the displaced set in the staging slot, committed to
        // .torrent_builder.old only after the binary succeeds, keeping it as
        // a backup for a later update --rollback; the next update replaces it.
        fs::path bundled_libs = temp_dir / ".torrent_builder";
        if (path_present(bundled_libs))
        {
            std::error_code ec;
            // A malformed bundle (a regular file, or a lib folder without any
            // regular-file dylib) must fail the update before staging replaces
            // the live libraries or their backup; installing it would brick
            // the CLI.
            const auto bundled_status = fs::symlink_status(bundled_libs, ec);
            if (ec)
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to inspect the bundled macOS CLI libraries: " + ec.message());
            }
            if (!fs::is_directory(bundled_status))
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to stage the macOS CLI libraries: "
                                         "bundled .torrent_builder is not a directory");
            }
            const fs::path bundled_lib_dir = bundled_libs / "lib";
            bool has_dylib = false;
            const auto lib_status = fs::symlink_status(bundled_lib_dir, ec);
            if (!ec && !fs::is_directory(lib_status))
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to stage the macOS CLI libraries: "
                                         "bundled .torrent_builder/lib is not a directory");
            }
            if (!ec)
            {
                // Manual increment: the throwing range-for increment would
                // bypass cleanup and the inspect-error mapping below.
                fs::directory_iterator it(bundled_lib_dir, ec);
                for (; !ec && it != fs::directory_iterator(); it.increment(ec))
                {
                    std::error_code entry_ec;
                    const auto entry_status = it->symlink_status(entry_ec);
                    if (entry_ec)
                    {
                        ec = entry_ec;
                        break;
                    }
                    if (fs::is_regular_file(entry_status) &&
                        it->path().extension() == ".dylib")
                    {
                        has_dylib = true;
                        break;
                    }
                }
            }
            if (ec && ec != std::errc::no_such_file_or_directory)
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to inspect the bundled macOS CLI libraries: " + ec.message());
            }
            if (!has_dylib)
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to stage the macOS CLI libraries: "
                                         "bundled .torrent_builder/lib contains no .dylib");
            }
            // Clear a stale staging slot so staging the new set never collides.
            // After the heal above, the paired backup is deliberately left
            // untouched on the bundled path: pre-binary failures below leave
            // it in place for binary.old. The displaced set is committed
            // only after the binary replacement succeeds; a commit failure
            // is ERR-logged
            // and may leave the displaced libraries in the staging slot.
            fs::remove_all(macos_libs_stage, ec);
            if (ec)
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to clear the stale staged macOS CLI libraries: " + ec.message());
            }
            // Stage the new set at the staging path; the live directory stays in
            // place until the atomic swap below.
            fs::rename(bundled_libs, macos_libs_stage, ec);
            if (ec)
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to stage the macOS CLI libraries: " + ec.message());
            }
            std::error_code target_ec;
            const auto target_status = fs::status(macos_libs_target, target_ec);
            if (target_ec && target_ec != std::errc::no_such_file_or_directory)
            {
                // status() fails with ELOOP on a symlink loop at the target;
                // the throwing exists() would bypass the staged-libraries and
                // temp cleanup below.
                std::error_code cleanup_ec;
                fs::remove_all(macos_libs_stage, cleanup_ec);
                if (cleanup_ec)
                {
                    log_message("Failed to remove the staged macOS CLI libraries at " +
                                    macos_libs_stage.string() + ": " + cleanup_ec.message(),
                                LogLevel::ERR);
                }
                cleanup_macos_temp();
                throw std::runtime_error("Failed to inspect the macOS CLI library directory: " +
                                         target_ec.message());
            }
            {
                // Plant the update phase marker in the staged set so it
                // travels atomically into live with the swap or rename
                // below; a crash after that point reconciles on entry.
                std::error_code marker_ec;
                const std::string phase =
                    macos_update_phase_marker(current_binary_path, fs::exists(target_status));
                if (phase.size() != 66)
                    marker_ec = std::make_error_code(std::errc::io_error);
                if (phase.size() != 66 || !publish_phase_marker(macos_libs_stage, phase, marker_ec))
                {
                    std::error_code cleanup_ec;
                    fs::remove_all(macos_libs_stage, cleanup_ec);
                    if (cleanup_ec)
                    {
                        log_message("Failed to remove the staged macOS CLI libraries at " +
                                        macos_libs_stage.string() + ": " + cleanup_ec.message(),
                                    LogLevel::ERR);
                    }
                    cleanup_macos_temp();
                    throw std::runtime_error("Failed to stage the macOS CLI libraries: " + marker_ec.message());
                }
            }
            if (fs::exists(target_status))
            {
                std::error_code swap_ec;
                if (!swap_macos_library_dirs(macos_libs_stage, macos_libs_target, swap_ec))
                {
                    std::error_code cleanup_ec;
                    fs::remove_all(macos_libs_stage, cleanup_ec);
                    if (cleanup_ec)
                    {
                        log_message("Failed to remove the staged macOS CLI libraries at " +
                                        macos_libs_stage.string() + ": " + cleanup_ec.message(),
                                    LogLevel::ERR);
                    }
                    cleanup_macos_temp();
                    throw std::runtime_error("Failed to swap macOS CLI libraries: " + swap_ec.message());
                }
                macos_libs_swapped = true;
            }
            else
            {
                std::error_code rename_ec;
                fs::rename(macos_libs_stage, macos_libs_target, rename_ec);
                if (rename_ec)
                {
                    std::error_code cleanup_ec;
                    fs::remove_all(macos_libs_stage, cleanup_ec);
                    if (cleanup_ec)
                    {
                        log_message("Failed to remove the staged macOS CLI libraries at " +
                                        macos_libs_stage.string() + ": " + cleanup_ec.message(),
                                    LogLevel::ERR);
                    }
                    cleanup_macos_temp();
                    throw std::runtime_error("Failed to install macOS CLI libraries: " + rename_ec.message());
                }
                macos_libs_swapped = true;
            }
            log_message("Installed macOS CLI libraries in " + macos_libs_target.string(), LogLevel::INFO);
        }
        else
        {
            // Libless zip: a stale backup left by an older bundled install
            // no longer pairs once binary.old is replaced below. After the
            // heal above, a remaining backup is moved aside and discarded
            // after the binary replacement succeeds (see the post-binary
            // commit block; best-effort and ERR-only there).
        }

        new_path = (temp_dir / "torrent_builder").string();
    }
#endif

    if (!make_executable(new_path))
    {
        const std::string lib_error = rollback_macos_libs();
        cleanup_macos_temp();
        throw std::runtime_error(
            append_lib_restore_error("Failed to set executable permissions on new binary", lib_error));
    }

#ifdef _WIN32
    try
    {
        fs::remove(old_path);
    }
    catch (const fs::filesystem_error &)
    {
    }
    try
    {
        fs::rename(current_binary_path, old_path);
        fs::rename(new_path, current_binary_path);
    }
    catch (const fs::filesystem_error &e)
    {
        log_message("Direct rename failed on Windows, falling back to batch script: " + std::string(e.what()), LogLevel::WARNING);
        std::string esc_current = escape_batch_path(current_binary_path);
        std::string esc_old = escape_batch_path(old_path);
        std::string esc_new = escape_batch_path(new_path);

        bool step1_done = fs::exists(old_path) && !fs::exists(current_binary_path);

        std::string script_path = current_binary_path + ".update.bat";
        {
            std::ofstream script(script_path);
            if (!script)
            {
                throw std::runtime_error("Failed to create update script");
            }
            script << "@echo off\n";
            script << "set tries=0\n";
            script << "timeout /t 2 /nobreak >nul\n";
            if (!step1_done)
            {
                script << ":retry_old\n";
                script << "move /y \"" << esc_current << "\" \"" << esc_old << "\" >nul 2>&1\n";
                script << "if not errorlevel 1 goto step2\n";
                script << "set /a tries+=1\n";
                script << "if %tries% geq 30 goto done\n";
                script << "timeout /t 1 /nobreak >nul\n";
                script << "goto retry_old\n";
            }
            script << ":step2\n";
            script << "set tries=0\n";
            script << ":retry_new\n";
            script << "move /y \"" << esc_new << "\" \"" << esc_current << "\" >nul 2>&1\n";
            script << "if not errorlevel 1 goto done\n";
            script << "set /a tries+=1\n";
            script << "if %tries% geq 30 goto done\n";
            script << "timeout /t 1 /nobreak >nul\n";
            script << "goto retry_new\n";
            script << ":done\n";
            script << "del \"%~f0\"\n";
        }

        SetEnvironmentVariableA("TB_LAUNCH_SCRIPT", script_path.c_str());
        std::string cmd = build_script_launch_cmd();
        int status = std::system(cmd.c_str());
        SetEnvironmentVariableA("TB_LAUNCH_SCRIPT", nullptr);
        if (status != 0)
        {
            fs::remove(script_path);
            throw std::runtime_error("Failed to launch update script");
        }
        log_message("Update scheduled via batch script: " + script_path, LogLevel::INFO);
        return UpdateResult::PendingRestart;
    }
#else
#ifdef __APPLE__
    if (!macos_libs_swapped)
    {
        // Mirror the libless zip path: restore libraries left in the backup
        // by an interrupted update, then leave any remaining stale backup
        // for the post-binary commit, which moves it aside only after
        // binary.old is replaced.
        fs::path plain_libs_target = fs::path(current_binary_path).parent_path() / ".torrent_builder";
        fs::path plain_libs_backup = fs::path(current_binary_path).parent_path() / ".torrent_builder.old";
        macos_libs_target = plain_libs_target;
        macos_libs_backup = plain_libs_backup;
        macos_libs_trash = fs::path(current_binary_path).parent_path() / ".torrent_builder.trash";
        macos_libs_stage = fs::path(current_binary_path).parent_path() / ".torrent_builder.stage";
        macos_libs_aside = fs::path(current_binary_path).parent_path() / ".torrent_builder.aside";
        reconcile_phase_marker();
        if (!is_real_directory(plain_libs_target) && path_present(plain_libs_backup))
        {
            std::error_code heal_ec;
            const auto backup_status = fs::symlink_status(plain_libs_backup, heal_ec);
            if (!fs::is_directory(backup_status))
            {
                if (!heal_ec)
                    heal_ec = std::make_error_code(std::errc::not_a_directory);
                log_message("macOS CLI library backup is not a directory: " + plain_libs_backup.string(),
                            LogLevel::ERR);
                cleanup_macos_temp();
                throw std::runtime_error("Failed to restore macOS CLI libraries after an interrupted update: " +
                                         heal_ec.message());
            }
            fs::rename(plain_libs_backup, plain_libs_target, heal_ec);
            if (heal_ec)
            {
                cleanup_macos_temp();
                throw std::runtime_error("Failed to restore macOS CLI libraries after an interrupted update: " +
                                         heal_ec.message());
            }
            log_message("Restored macOS CLI libraries after an interrupted update", LogLevel::WARNING);
        }
        // A stale backup remaining after the heal no longer pairs once
        // binary.old is replaced below; it is moved aside and discarded
        // after the binary replacement succeeds (see the post-binary
        // commit block; best-effort and ERR-only there).
    }
#endif
#ifdef __APPLE__
    if (!macos_libs_swapped && is_real_directory(macos_libs_target))
    {
        // Libless/plain updates never swap the libraries, so a crash
        // between the binary replacement and the post-binary commit would
        // leave the stale backup silently rollback-trusted. Plant the
        // libless phase marker in live before touching the binary;
        // entry reconcile (from either update or rollback) vacates the
        // stale backup and keeps the live set untouched.
        const std::string phase = "L" + compute_sha256(current_binary_path);
        std::error_code marker_ec;
        if (phase.size() != 65)
            marker_ec = std::make_error_code(std::errc::io_error);
        if (phase.size() != 65 || !publish_phase_marker(macos_libs_target, phase, marker_ec))
        {
            cleanup_macos_temp();
            throw std::runtime_error("Failed to stage the macOS CLI libraries: " + marker_ec.message());
        }
    }
#endif
    try
    {
        // Windows never reaches this block: its separate branch above keeps
        // its own pre-remove. On POSIX, rename atomically replaces a
        // regular-file destination, so no pre-remove is needed here (a crash
        // after a pre-remove would lose the rollback binary).
        std::error_code rename_ec;
        std::error_code remove_ec;
        fs::rename(current_binary_path, old_path, rename_ec);
        if (rename_ec)
        {
            // A directory destination blocks the rename as well; remove a
            // directory as a whole and any other non-regular destination
            // present here as the link/entry itself, then retry once only
            // when removal succeeds. Other failures fall through to the
            // throw below.
            std::error_code dest_ec;
            const auto dest_status = fs::symlink_status(old_path, dest_ec);
            if (!dest_ec && dest_status.type() != fs::file_type::not_found &&
                !fs::is_regular_file(dest_status))
            {
                if (fs::is_directory(dest_status))
                    fs::remove_all(old_path, remove_ec);
                else
                    fs::remove(old_path, remove_ec);
                if (!remove_ec)
                    fs::rename(current_binary_path, old_path, rename_ec);
            }
        }
        if (rename_ec)
        {
            std::string message = "rename failed";
            if (remove_ec)
                message += ": destination removal failed: " + remove_ec.message();
            throw fs::filesystem_error(message, current_binary_path, old_path, rename_ec);
        }
    }
    catch (const fs::filesystem_error &e)
    {
        const std::string lib_error = rollback_macos_libs();
        cleanup_macos_temp();
        throw std::runtime_error(
            append_lib_restore_error("Failed to backup current binary: " + std::string(e.what()), lib_error));
    }

    try
    {
        std::error_code rename_ec;
        fs::rename(new_path, current_binary_path, rename_ec);
        if (rename_ec)
        {
            if (rename_ec == std::errc::cross_device_link)
            {
                fs::copy_file(new_path, current_binary_path, fs::copy_options::overwrite_existing);
                if (!make_executable(current_binary_path))
                {
                    throw fs::filesystem_error("failed to set executable permissions after cross-device copy",
                                               current_binary_path, new_path,
                                               std::make_error_code(std::errc::operation_not_permitted));
                }
                std::error_code remove_ec;
                fs::remove(new_path, remove_ec);
            }
            else
            {
                throw fs::filesystem_error("rename failed", new_path, current_binary_path, rename_ec);
            }
        }
    }
    catch (const fs::filesystem_error &e)
    {
        try
        {
            fs::rename(old_path, current_binary_path);
        }
        catch (const fs::filesystem_error &)
        {
            const std::string lib_error = rollback_macos_libs();
            cleanup_macos_temp();
            throw std::runtime_error(append_lib_restore_error(
                "Failed to replace binary and rollback also failed. "
                "The binary may be in an inconsistent state. "
                "Original error: " + std::string(e.what()),
                lib_error));
        }
        const std::string lib_error = rollback_macos_libs();
        cleanup_macos_temp();
        throw std::runtime_error(
            append_lib_restore_error("Failed to replace binary (rolled back): " + std::string(e.what()), lib_error));
    }
#endif

#ifdef __APPLE__
    {
        std::error_code aside_clear_ec;
        fs::remove_all(macos_libs_aside, aside_clear_ec);
        if (aside_clear_ec)
        {
            log_message("Failed to clear the stale aside macOS CLI libraries at " +
                            macos_libs_aside.string() + ": " + aside_clear_ec.message(),
                        LogLevel::ERR);
        }
    }
    if (macos_libs_swapped)
    {
        // Binary replacement succeeded, so binary.old now pairs with the
        // displaced previous libraries. Commit them from the staging slot:
        // swap exchanges them with the stale backup orphaned by the binary
        // swap, then the orphan is discarded from the slot. The remove-first
        // fallback covers an absent or non-directory backup, which the swap
        // helper refuses. Commit failures never fail the update: the new
        // binary and live libraries are already in place, and a leftover
        // staging slot is inert until a later bundled staging attempt reaches the stage-clear.
        // Residual stale-backup risk per failure branch: a swap failure needs
        // renamex_np to fail on pre-verified same-parent real directories
        // after the binary renames proved the parent writable; on failure
        // the stale backup is vacated aside and the commit retried by
        // rename. A fallback remove failure leaves a non-directory backup
        // that rollback rejects before touching the libraries, likewise
        // vacated aside here. Fallback-rename and marker failures leave
        // the backup absent, which rollback skips; a discard failure
        // keeps the correct backup in .old with only the stage orphaned.
        // Rollback and heal never read the aside slot.
        if (path_present(macos_libs_stage))
        {
            if (is_real_directory(macos_libs_backup))
            {
                // Gate the exchange on the stage C-plant: without it a
                // crash after the swap would leave the correct backup
                // markerless in .old and reconcile would vacate it for
                // the stale orphan. Plant failure falls back to
                // vacate-aside plus rename, like a swap failure.
                const bool planted = publish_stage_committed_phase();
                std::error_code swap_ec;
                const bool swapped = planted && swap_macos_library_dirs(macos_libs_stage, macos_libs_backup, swap_ec);
                if (swapped)
                {
                    publish_committed_phase();
                    std::error_code remove_ec;
                    fs::remove_all(macos_libs_stage, remove_ec);
                    if (remove_ec)
                    {
                        log_message("Failed to remove the stale macOS CLI library backup at " +
                                        macos_libs_stage.string() + ": " + remove_ec.message(),
                                    LogLevel::ERR);
                    }
                }
                else
                {
                    if (planted)
                    {
                        log_message("Failed to commit the previous macOS CLI libraries to " +
                                        macos_libs_backup.string() + ": " + swap_ec.message(),
                                    LogLevel::ERR);
                    }
                    if (vacate_backup_aside() && path_present(macos_libs_stage))
                    {
                        publish_stage_committed_phase();
                        std::error_code rename_ec;
                        fs::rename(macos_libs_stage, macos_libs_backup, rename_ec);
                        if (rename_ec)
                        {
                            log_message("Failed to commit the previous macOS CLI libraries to " +
                                            macos_libs_backup.string() + ": " + rename_ec.message(),
                                        LogLevel::ERR);
                        }
                        else
                        {
                            publish_committed_phase();
                        }
                    }
                }
            }
            else
            {
                std::error_code clear_ec;
                fs::remove_all(macos_libs_backup, clear_ec);
                if (!clear_ec)
                {
                    publish_stage_committed_phase();
                    std::error_code rename_ec;
                    fs::rename(macos_libs_stage, macos_libs_backup, rename_ec);
                    if (rename_ec)
                    {
                        log_message("Failed to commit the previous macOS CLI libraries to " +
                                        macos_libs_backup.string() + ": " + rename_ec.message(),
                                    LogLevel::ERR);
                    }
                    else
                    {
                        publish_committed_phase();
                    }
                }
                else
                {
                    log_message("Failed to commit the previous macOS CLI libraries to " +
                                    macos_libs_backup.string() + ": " + clear_ec.message(),
                                LogLevel::ERR);
                    if (vacate_backup_aside() && path_present(macos_libs_stage))
                    {
                        publish_stage_committed_phase();
                        std::error_code rename_ec;
                        fs::rename(macos_libs_stage, macos_libs_backup, rename_ec);
                        if (rename_ec)
                        {
                            log_message("Failed to commit the previous macOS CLI libraries to " +
                                            macos_libs_backup.string() + ": " + rename_ec.message(),
                                        LogLevel::ERR);
                        }
                        else
                        {
                            publish_committed_phase();
                        }
                    }
                }
            }
        }
        else
        {
            // Fresh install displaced no libraries; clear any stale backup
            // orphaned by the binary swap so it cannot pair with binary.old,
            // then leave an empty backup directory as the committed marker
            // that the predecessor shipped no bundled libraries. Rollback
            // swaps the marker in and deletes the new libraries instead of
            // leaving them paired with the old binary. The marker records
            // only the committed pairing, never an in-flight update phase.
            std::error_code clear_ec;
            fs::remove_all(macos_libs_backup, clear_ec);
            if (clear_ec)
            {
                log_message("Failed to remove the stale macOS CLI library backup at " +
                                macos_libs_backup.string() + ": " + clear_ec.message(),
                            LogLevel::ERR);
                vacate_backup_aside();
            }
            if (!path_present(macos_libs_backup))
            {
                std::error_code marker_ec;
                fs::create_directories(macos_libs_backup, marker_ec);
                if (marker_ec)
                {
                    log_message("Failed to create the empty macOS CLI library backup marker at " +
                                    macos_libs_backup.string() + ": " + marker_ec.message(),
                                LogLevel::ERR);
                }
                else
                {
                    publish_committed_phase();
                }
            }
        }
    }
    else
    {
        // Libless/plain update: binary.old was just replaced, so the stale
        // backup no longer pairs with it. Move the backup aside and discard
        // it here, after binary replacement succeeds. Failures are only
        // ERR-logged, mirroring the bundled commit. When the trash clear
        // fails, vacate the backup aside instead: a stale .old left in
        // place would be swapped into live by a later rollback. A failed
        // rename-aside likewise falls back to vacating aside. A trash
        // leftover from a failed discard is retried at the next
        // libless/plain commit clear.
        std::error_code clear_ec;
        fs::remove_all(macos_libs_trash, clear_ec);
        if (clear_ec)
        {
            log_message("Failed to clear the stale trashed macOS CLI libraries at " +
                            macos_libs_trash.string() + ": " + clear_ec.message(),
                        LogLevel::ERR);
            vacate_backup_aside();
        }
        else if (path_present(macos_libs_backup))
        {
            std::error_code rename_ec;
            fs::rename(macos_libs_backup, macos_libs_trash, rename_ec);
            if (rename_ec)
            {
                log_message("Failed to move the stale macOS CLI library backup aside to " +
                                macos_libs_trash.string() + ": " + rename_ec.message(),
                            LogLevel::ERR);
                vacate_backup_aside();
            }
            else
            {
                std::error_code remove_ec;
                fs::remove_all(macos_libs_trash, remove_ec);
                if (remove_ec)
                {
                    log_message("Failed to remove the stale macOS CLI library backup at " +
                                    macos_libs_trash.string() + ": " + remove_ec.message(),
                                LogLevel::ERR);
                }
            }
        }
        if (!path_present(macos_libs_backup))
        {
            std::error_code marker_ec;
            fs::remove(macos_libs_target / ".tb-swap-phase", marker_ec);
            if (marker_ec && marker_ec != std::errc::no_such_file_or_directory)
            {
                log_message("Failed to remove the macOS CLI library phase marker at " +
                                (macos_libs_target / ".tb-swap-phase").string() + ": " + marker_ec.message(),
                            LogLevel::ERR);
            }
        }
    }
#endif

    cleanup_macos_temp();

    return UpdateResult::Success;
}

UpdateResult Updater::perform_rollback(const std::string &current_binary_path)
{
    log_message("Starting rollback for: " + current_binary_path, LogLevel::INFO);
    std::string old_path = get_old_binary_path(current_binary_path);

    {
        std::error_code exists_ec;
        const bool old_exists = fs::exists(old_path, exists_ec);
        if (exists_ec && exists_ec != std::errc::no_such_file_or_directory)
        {
            throw std::runtime_error("Rollback failed: previous binary is not a regular file (" + old_path +
                                     "): " + exists_ec.message());
        }
        if (!old_exists)
        {
            throw std::runtime_error("No previous version found to rollback to (" + old_path + " does not exist)");
        }
    }

    {
        std::error_code status_ec;
        const auto old_status = fs::symlink_status(old_path, status_ec);
        if (status_ec || !fs::is_regular_file(old_status))
        {
            std::string message = "Rollback failed: previous binary is not a regular file (" + old_path + ")";
            if (status_ec)
                message += ": " + status_ec.message();
            throw std::runtime_error(message);
        }
    }

#ifdef _WIN32
    try
    {
        fs::rename(old_path, current_binary_path);
        return UpdateResult::Success;
    }
    catch (const fs::filesystem_error &e)
    {
        log_message("Direct rename failed on Windows rollback, falling back to batch script: " + std::string(e.what()), LogLevel::WARNING);
    }

    std::string esc_current = escape_batch_path(current_binary_path);
    std::string esc_old = escape_batch_path(old_path);

    std::string script_path = current_binary_path + ".rollback.bat";
    {
        std::ofstream script(script_path);
        if (!script)
        {
            throw std::runtime_error("Failed to create rollback script");
        }
        script << "@echo off\n";
        script << "set tries=0\n";
        script << "timeout /t 2 /nobreak >nul\n";
        script << ":retry\n";
        script << "move /y \"" << esc_old << "\" \"" << esc_current << "\" >nul 2>&1\n";
        script << "if not errorlevel 1 goto done\n";
        script << "set /a tries+=1\n";
        script << "if %tries% geq 30 goto done\n";
        script << "timeout /t 1 /nobreak >nul\n";
        script << "goto retry\n";
        script << ":done\n";
        script << "del \"%~f0\"\n";
    }

    SetEnvironmentVariableA("TB_LAUNCH_SCRIPT", script_path.c_str());
    std::string cmd = build_script_launch_cmd();
    int status = std::system(cmd.c_str());
    SetEnvironmentVariableA("TB_LAUNCH_SCRIPT", nullptr);
    if (status != 0)
    {
        fs::remove(script_path);
        throw std::runtime_error("Failed to launch rollback script");
    }
    log_message("Rollback scheduled via batch script: " + script_path, LogLevel::INFO);
    return UpdateResult::PendingRestart;
#else
#ifdef __APPLE__
    // Restore the previous libraries before touching the binary, so a library
    // failure leaves the backup binary in place and rollback can be retried.
    fs::path rollback_libs = fs::path(current_binary_path).parent_path() / ".torrent_builder";
    fs::path rollback_old_libs = fs::path(current_binary_path).parent_path() / ".torrent_builder.old";
    bool rollback_libs_swapped = false;
    bool rollback_libs_moved = false;
    auto undo_rollback_libs = [&]() -> std::string {
        std::error_code ec;
        if (rollback_libs_swapped)
        {
            std::error_code swap_ec;
            if (!swap_macos_library_dirs(rollback_old_libs, rollback_libs, swap_ec))
                return swap_ec.message();
            return {};
        }
        if (rollback_libs_moved)
        {
            fs::rename(rollback_libs, rollback_old_libs, ec);
            return ec ? ec.message() : std::string{};
        }
        return {};
    };
    auto validate_rollback_backup = [&]() {
        std::error_code ec;
        const auto old_status = fs::symlink_status(rollback_old_libs, ec);
        if (!fs::is_directory(old_status))
        {
            if (!ec)
                ec = std::make_error_code(std::errc::not_a_directory);
            log_message("macOS CLI library backup is not a directory: " + rollback_old_libs.string(),
                        LogLevel::ERR);
            throw std::runtime_error("Rollback failed to restore the previous macOS libraries: " +
                                     ec.message());
        }
    };
    bool rollback_resumed = false;
    if (is_real_directory(rollback_libs))
    {
        if (const auto marker = read_phase_marker(rollback_libs))
        {
            if (*marker == "R")
            {
                // A crashed rollback already swapped or moved the backup
                // into live (the marker travelled with it); resume without
                // swapping again. The marker is replaced by the committed
                // phase only after the binary rollback succeeds.
                rollback_resumed = true;
                if (path_present(rollback_old_libs))
                {
                    validate_rollback_backup();
                    rollback_libs_swapped = true;
                }
                else
                {
                    rollback_libs_moved = true;
                }
            }
            else if (!marker->empty() && ((*marker)[0] == 'U' || (*marker)[0] == 'L'))
            {
                // An interrupted update left this marker: reconcile it here
                // (the update entry may be unreachable when the new binary
                // is already latest), then fall through to the normal
                // rollback swap below.
                reconcile_macos_phase_marker(rollback_libs, rollback_old_libs,
                                             fs::path(current_binary_path).parent_path() / ".torrent_builder.stage",
                                             fs::path(current_binary_path).parent_path() / ".torrent_builder.aside",
                                             current_binary_path, old_path);
            }
            else if (!marker->empty() && (*marker)[0] == 'C')
            {
                std::error_code ec;
                fs::remove(rollback_libs / ".tb-swap-phase", ec);
                if (ec)
                {
                    log_message("Failed to remove the committed macOS CLI library phase marker at " +
                                    (rollback_libs / ".tb-swap-phase").string() + ": " + ec.message(),
                                LogLevel::ERR);
                }
            }
            else
            {
                throw std::runtime_error("Rollback failed to restore the previous macOS libraries: "
                                         "unrecognized phase marker in " +
                                         rollback_libs.string());
            }
        }
    }
    if (!rollback_resumed && path_present(rollback_old_libs))
    {
        validate_rollback_backup();
        std::error_code marker_ec;
        if (!publish_phase_marker(rollback_old_libs, "R", marker_ec))
        {
            throw std::runtime_error("Rollback failed to restore the previous macOS libraries: " +
                                     marker_ec.message());
        }
        if (is_real_directory(rollback_libs))
        {
            std::error_code swap_ec;
            if (!swap_macos_library_dirs(rollback_old_libs, rollback_libs, swap_ec))
            {
                throw std::runtime_error("Rollback failed to restore the previous macOS libraries: " +
                                         swap_ec.message());
            }
            rollback_libs_swapped = true;
        }
        else
        {
            std::error_code ec;
            fs::rename(rollback_old_libs, rollback_libs, ec);
            if (ec)
            {
                throw std::runtime_error("Rollback failed to restore the previous macOS libraries: " + ec.message());
            }
            rollback_libs_moved = true;
        }
    }
#endif

    std::string temp_path = current_binary_path + ".rbtmp";
    try
    {
        fs::rename(current_binary_path, temp_path);
    }
    catch (const fs::filesystem_error &e)
    {
        std::string message = "Rollback failed: " + std::string(e.what());
#ifdef __APPLE__
        const std::string undo_error = undo_rollback_libs();
        if (!undo_error.empty())
        {
            message += " (the macOS libraries could not be restored: " + undo_error + ")";
        }
#endif
        throw std::runtime_error(message);
    }

    try
    {
        fs::rename(old_path, current_binary_path);
    }
    catch (const fs::filesystem_error &e)
    {
        try { fs::rename(temp_path, current_binary_path); }
        catch (const fs::filesystem_error &restore_err)
        {
            log_message("Rollback restore also failed: " + std::string(restore_err.what()) +
                        " — binary may be missing at " + current_binary_path + ", backup at " + temp_path, LogLevel::ERR);
        }
        std::string message = "Rollback failed: " + std::string(e.what());
#ifdef __APPLE__
        const std::string undo_error = undo_rollback_libs();
        if (!undo_error.empty())
        {
            message += " (the macOS libraries could not be restored: " + undo_error + ")";
        }
#endif
        throw std::runtime_error(message);
    }

    try
    {
        fs::remove(temp_path);
    }
    catch (const fs::filesystem_error &)
    {
    }
#endif

#ifdef __APPLE__
    if (rollback_libs_swapped)
    {
        std::error_code ec;
        fs::remove_all(rollback_old_libs, ec);
        if (ec)
        {
            log_message("Failed to remove the new macOS libraries at " + rollback_old_libs.string() + ": " +
                            ec.message(),
                        LogLevel::WARNING);
        }
    }
    if (rollback_libs_swapped || rollback_libs_moved)
    {
        const std::string hash = compute_sha256(current_binary_path);
        std::error_code ec;
        if (hash.size() != 64)
            ec = std::make_error_code(std::errc::io_error);
        if (hash.size() != 64 || !publish_phase_marker(rollback_libs, "C" + hash, ec))
        {
            log_message("Failed to record the committed macOS CLI library phase at " +
                            (rollback_libs / ".tb-swap-phase").string() + ": " + ec.message(),
                        LogLevel::ERR);
        }
        log_message("Restored macOS CLI libraries for rollback", LogLevel::INFO);
    }
#endif

    return UpdateResult::Success;
}
