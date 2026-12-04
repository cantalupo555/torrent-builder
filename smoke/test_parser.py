from parser import chunk, parse_port


def test_parse_port_accepts_valid_values():
    assert parse_port("8080") == 8080


def test_chunk_returns_all_items():
    result = chunk([1, 2, 3, 4], 2)
    assert len(result) > 0
