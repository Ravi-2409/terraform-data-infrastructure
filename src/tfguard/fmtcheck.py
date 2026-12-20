"""An offline approximation of `terraform fmt -check`.

It re-implements the three layout rules of HashiCorp's hclwrite formatter that
humans most often get wrong:

1. Indentation: two spaces per open bracket level. hclwrite keeps a stack of
   the *net* brackets opened per line (a line like `tags = merge(x, {` opens
   two brackets but adds ONE indent level).
2. `=` alignment: consecutive lines that are complete `key = value`
   assignments form a chain whose `=` signs line up one space after the
   longest key. A line whose value opens a multi-line expression (net
   brackets > 0), a blank line or a comment line ends the chain.
3. Trailing comment alignment: consecutive lines with trailing comments line
   their comments up one space after the longest code part.

It does not cover everything `terraform fmt` does (e.g. spaces around
operators), so CI still runs the real `terraform fmt -check`.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

OPEN = "([{"
CLOSE = ")]}"
HEREDOC_RE = re.compile(r"<<-?([A-Za-z_][A-Za-z0-9_]*)\s*$")


@dataclass
class Line:
    number: int
    text: str
    code: str  # text without trailing comment, right-stripped
    comment_col: int | None  # column where a trailing comment starts
    is_comment_only: bool
    eq_col: int | None  # column of the first assignment '='
    net_from_eq: int  # bracket balance from '=' to end of code
    net: int  # bracket balance of the whole code part
    opens_heredoc: str | None


def _scan(text: str) -> tuple[list[tuple[int, str]], int | None]:
    """Return significant (column, char) pairs outside strings and the column
    where a comment starts (or None). Interpolation brackets inside strings
    always balance within a line, so they are skipped entirely."""
    out: list[tuple[int, str]] = []
    i, n = 0, len(text)
    # stack of contexts: "code" or "str"; template interpolations push "code".
    stack = ["code"]
    while i < n:
        ch = text[i]
        ctx = stack[-1]
        if ctx == "str":
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                stack.pop()
            elif text.startswith(("${", "%{"), i) and not text.startswith(("$${", "%%{"), i - 1):
                stack.append("interp")
                i += 2
                continue
            i += 1
            continue
        # code or interp
        if ch == '"':
            stack.append("str")
        elif ch == "#" or text.startswith("//", i):
            if len(stack) == 1:
                return out, i
        elif ch == "{" and ctx == "interp":
            stack.append("interp-brace")
        elif ch == "}" and ctx in ("interp", "interp-brace"):
            stack.pop()
        elif len(stack) == 1:
            out.append((i, ch))
        elif ctx == "interp-brace" and ch in "{}":
            pass
        i += 1
    return out, None


def _bracket_change(ch: str) -> int:
    return 1 if ch in OPEN else -1 if ch in CLOSE else 0


def parse_lines(text: str) -> list[Line | None]:
    """None marks heredoc body lines (left untouched by the formatter)."""
    result: list[Line | None] = []
    heredoc_end: str | None = None
    for number, raw in enumerate(text.splitlines(), start=1):
        if heredoc_end is not None:
            result.append(None)
            if raw.strip() == heredoc_end:
                heredoc_end = None
            continue
        sig, comment_at = _scan(raw)
        code = (raw[:comment_at] if comment_at is not None else raw).rstrip()
        stripped = raw.strip()
        is_comment_only = bool(stripped) and comment_at is not None and not code.strip()
        eq_col = None
        net_from_eq = 0
        first_token_col = len(raw) - len(raw.lstrip())
        for idx, (col, ch) in enumerate(sig):
            if ch != "=":
                continue
            prev = raw[col - 1] if col > 0 else ""
            nxt = raw[col + 1] if col + 1 < len(raw) else ""
            if prev in "=!<>" or nxt in "=>":
                continue
            if col == first_token_col:
                break
            eq_col = col
            net_from_eq = sum(_bracket_change(c) for _, c in sig[idx:])
            break
        heredoc = HEREDOC_RE.search(code)
        net = sum(_bracket_change(c) for _, c in sig)
        result.append(
            Line(
                number=number,
                text=raw,
                code=code,
                comment_col=comment_at if (comment_at is not None and code.strip()) else None,
                is_comment_only=is_comment_only,
                eq_col=eq_col if (eq_col is not None and net_from_eq == 0) else None,
                net_from_eq=net_from_eq,
                net=net,
                opens_heredoc=heredoc.group(1) if heredoc else None,
            )
        )
        if heredoc:
            heredoc_end = heredoc.group(1)
    return result


def check_text(text: str) -> list[str]:
    """Return human readable formatting problems (empty list = looks formatted)."""
    problems: list[str] = []
    lines = parse_lines(text)

    # 1. indentation (hclwrite's stack of net brackets per line)
    indents: list[int] = []
    for line in lines:
        if line is None or not line.text.strip():
            continue
        if line.net > 0:
            expected = 2 * len(indents)
            indents.append(line.net)
        elif line.net < 0:
            closed = -line.net
            while closed > 0 and indents:
                if closed > indents[-1]:
                    closed -= indents.pop()
                elif closed < indents[-1]:
                    indents[-1] -= closed
                    closed = 0
                else:
                    indents.pop()
                    closed = 0
            expected = 2 * len(indents)
        else:
            expected = 2 * len(indents)
        actual = len(line.text) - len(line.text.lstrip(" "))
        if actual != expected:
            problems.append(f"line {line.number}: indent {actual}, expected {expected}")

    # 2. '=' alignment chains and 3. comment alignment chains
    def close_chain(chain: list[Line], kind: str) -> None:
        if kind == "assign":
            target = max(len(ln.text[: ln.eq_col].rstrip()) for ln in chain) + 1
            for ln in chain:
                if ln.eq_col != target:
                    problems.append(
                        f"line {ln.number}: '=' at column {ln.eq_col}, expected {target}"
                    )
        else:
            target = max(len(ln.code) for ln in chain) + 1
            for ln in chain:
                if ln.comment_col != target:
                    problems.append(
                        f"line {ln.number}: comment at column {ln.comment_col}, expected {target}"
                    )

    for kind in ("assign", "comment"):
        chain: list[Line] = []
        for line in [*lines, None]:
            member = line is not None and (
                line.eq_col is not None if kind == "assign" else line.comment_col is not None
            )
            if member:
                chain.append(line)  # type: ignore[arg-type]
            elif chain:
                close_chain(chain, kind)
                chain = []

    for line in lines:
        if line is not None and line.eq_col is not None:
            after = line.text[line.eq_col + 1 :]
            if after[:1] != " " or after[1:2] == " ":
                problems.append(f"line {line.number}: exactly one space after '='")
    return problems


def check_file(path: Path) -> list[str]:
    return [f"{path}: {p}" for p in check_text(Path(path).read_text(encoding="utf-8"))]
