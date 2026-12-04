"""Validation for the smoke configuration."""

MIN_TIMEOUT = 1
MAX_TIMEOUT = 3600


def validate(config):
    timeout = config.get("timeout", 30)
    if not isinstance(timeout, int) or not MIN_TIMEOUT <= timeout <= MAX_TIMEOUT:
        raise ValueError("timeout must be between 1 and 3600 seconds")
    retries = config.get("retries", 0)
    if not isinstance(retries, int) or retries < 0:
        raise ValueError("retries must be zero or more")
    return {"timeout": timeout, "retries": retries}
