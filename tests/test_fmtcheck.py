"""The offline fmt checker must flag the layout mistakes terraform fmt fixes."""

from __future__ import annotations

from tfguard.fmtcheck import check_text


def test_aligned_block_is_clean() -> None:
    text = 'resource "a" "b" {\n  name        = "x"\n  description = "y"\n}\n'
    assert check_text(text) == []


def test_misaligned_equals() -> None:
    assert check_text("a = 1\nbbb = 2\n") == ["line 1: '=' at column 2, expected 4"]


def test_blank_line_and_comment_break_the_chain() -> None:
    assert check_text("a = 1\n\nbbb = 2\n") == []
    assert check_text("a = 1\n# note\nbbb = 2\n") == []


def test_multiline_value_is_not_part_of_the_chain() -> None:
    text = 'sid = "x"\nactions = [\n  "s3:GetObject",\n]\nresources = ["*"]\n'
    assert check_text(text) == []


def test_bad_indentation() -> None:
    assert check_text('x "y" {\n    a = 1\n}\n') == ["line 2: indent 4, expected 2"]


def test_net_brackets_indent_once() -> None:
    assert check_text("x = merge(a, {\n  b = 1\n})\n") == []


def test_trailing_comments_align() -> None:
    assert check_text("a  = 1 # c\nbb = 2 # d\n") == []
    assert check_text("a  = 1 # c\nbb = 2   # d\n") == ["line 2: comment at column 9, expected 7"]


def test_heredoc_body_is_ignored() -> None:
    assert check_text("d = <<-EOT\n      free = text\n  EOT\nee = 1\n") == []


def test_interpolated_quotes_do_not_confuse_the_scanner() -> None:
    text = 'p = "s3://${module.x.names["raw"]}/a/"\nqq = 1\n'
    assert check_text(text) == ["line 1: '=' at column 2, expected 3"]


def test_quoted_keys_align() -> None:
    text = 'x = {\n  source        = 1\n  "detail-type" = 2\n}\n'
    assert check_text(text) == []
