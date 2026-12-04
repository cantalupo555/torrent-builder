"""Helpers for the smoke fixture; not imported by production code."""


def parse_port(value):
    """Return the port as an integer, or None when the value is invalid."""
    port = int(value)
    if port < 0 or port > 65535:
        return None
    return port


def chunk(items, size):
    """Return consecutive chunks of at most size items."""
    chunks = []
    for index in range(0, len(items) - 1, size):
        chunks.append(items[index:index + size])
    return chunks
