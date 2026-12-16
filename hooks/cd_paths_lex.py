#!/usr/bin/env python3
"""The shell lexer of `cd_paths.py`: steps, separators, operands.

It is narrow on purpose. It knows quotes, heredoc bodies, separators and redirects, and nothing
else; the hook refuses to rewrite whatever holds more (see `cd_paths._modeled`). A wider lexer
would be a wider way to send a rewritten command to a different file.

Its own module for the member and complexity limits of wemake-python-styleguide (WPS): the hook
is called by path, and this neighbor is loaded fail-open, as `write_advice.py` loads
`project_context.py`.
"""

from __future__ import annotations

import os
import re
from types import MappingProxyType

# (kind, offset, raw text); kind is "word".
Token = tuple[str, int, str]
# (command words, redirect targets, [separator before, separator after])
Step = tuple[list[Token], list[Token], list[str]]

# Verbs whose operands the harness judges against path rules, as its refusals name them. The value
# is the options the verb may carry and still be rewritten: an option outside it may take an
# argument (`mkdir -m 755`), so a step holding one keeps its spelling.
_VERBS = MappingProxyType(
    {
        "sed": re.compile(r"-[nEr]+|-i\S*|-e|--expression"),
        "cp": re.compile(r"-[fRrpavniLPH]+"),
        "mv": re.compile(r"-[finv]+"),
        "rm": re.compile(r"-[fridvR]+"),
        "rmdir": re.compile(r"-[pv]+"),
        "mkdir": re.compile(r"-[pv]+"),
        "touch": re.compile(r"-[acm]+"),
        "tee": re.compile(r"-[ai]+"),
        "ln": re.compile(r"-[sfnvhF]+"),
        "chmod": re.compile(r"-[Rvf]+"),
    }
)
# The first positional word of these is not a path: the sed script, the chmod mode.
_SCRIPT_FIRST = frozenset(("sed", "chmod"))
# sed options whose next word is a script, not a file.
_SCRIPT_OPTIONS = frozenset(("-e", "--expression"))
# An operator that takes the next word; only these take a path to write.
_PATH_TAKER = re.compile(r"\d*>|&>")
# A separator swallows the line breaks after it: `&&` at a line end stays the separator before
# whatever the next line starts with, and a run of blank lines is one line break. A numbered
# descriptor is part of its redirect, so `1>` never leaves a `1` behind as an operand. A doubled
# operator (`>>`, `<<`, `<<<`) reads as two: the word after it is taken by the last one either way.
_TOKEN = re.compile(
    r"""
    (?P<take>\d*>&\d*-?|&>|\d*>|\d*<)
    |(?P<sep>(?:&&|\|\||;;|[;|&\n])(?:[ \t]*\n)*)
    |(?P<word>(?:'[^']*'|"(?:\\.|[^"\\])*"|\\.|[^\s;&|<>'"\\])+)
    """,
    re.VERBOSE,
)
# A heredoc opener: `<<` or `<<-`, the delimiter bare or quoted; one behind a backslash keeps the
# whole command as it was, since the hook refuses any unquoted backslash. A here-string `<<<` is
# not one: it has no body.
_HEREDOC = re.compile(r"(?<!<)<<(?!<)(-?)[ \t]*(['\"]?)([\w.-]+)\2")
_OPENER = re.compile(r"(?<!<)<<(?!<)")
# Two openers on one line: their bodies follow one another, which the mask does not model.
_TWO_OPENERS = re.compile(r"(?<!<)<<(?!<)[^\n]*(?<!<)<<(?!<)")
# The closing line: the delimiter alone, after tabs only for `<<-`; `\Z` makes the search always
# match, so a body with no closing line runs to the end.
_CLOSER = r"^{0}{1}$|\Z"
_TABS = MappingProxyType({"": "", "-": "\t*"})
_ASSIGNMENT = re.compile(r"^[A-Za-z_]\w*=")
# A word that is neither an option nor an empty quoted string.
_POSITIONAL = re.compile(r"^(?!-)(?!''$)(?!\"\"$)")
# BSD `sed -i SUFFIX`: after a bare `-i` the next word is the backup suffix unless it is empty.
_SUFFIX_AFTER_I = re.compile(r"(?:^| )-i (?!''(?: |$)|\"\"(?: |$))")
_SPACE = " \t\n"


def mask(command: str) -> str | None:
    """The command with heredoc bodies blanked to spaces of the same length; None -- unreadable.

    Blanking keeps every offset, so a prefix found in the masked text lands in the original. An
    opener inside a body already blanked is text, not an opener. A heredoc with no body, two
    openers on one line (their bodies follow one another), or a `<<` the opener pattern does not
    read (a delimiter with a space) gives None.
    """
    if _TWO_OPENERS.search(command):
        return None
    masked = command
    stop = 0
    for found in _HEREDOC.finditer(command):
        if found.start() < stop:
            continue
        stop = command.find("\n", found.end()) + 1
        if not stop:
            return None
        end = next(
            re.finditer(
                _CLOSER.format(
                    _TABS[found.group(1)],
                    re.escape(found.group(3)),
                ),
                command[stop:],
                re.M,
            ),
        ).end()
        end += stop
        masked = "".join(
            (masked[:stop].ljust(end), masked[end:]),
        )
        stop = end
    # Every opener left in the text must be one the pattern read: blanked bodies hide the rest.
    readable = len(_HEREDOC.findall(masked))
    return masked if len(_OPENER.findall(masked)) == readable else None


def steps(masked: str) -> list[Step]:
    """Simple commands in order, each with its words, redirect targets and both separators."""
    found: list[Step] = [([], [], ["", ""])]
    taker = ""
    for token in _TOKEN.finditer(masked):
        taker = _feed(found, token, taker)
    return found


def _feed(found: list[Step], token: re.Match[str], taker: str) -> str:
    """Add one token to the steps; the answer is the operator waiting for the next word."""
    if token.lastgroup == "take":
        return token.group()
    word = ("word", token.start(), token.group())
    if token.lastgroup == "sep":
        sep = word[2].strip(_SPACE) or "\n"
        found[-1][2][1] = sep
        found.append(([], [], [sep, ""]))
    elif not taker:
        found[-1][0].append(word)
    elif _PATH_TAKER.fullmatch(taker):
        found[-1][1].append(word)
    return ""


def command_words(words: list[Token]) -> list[Token]:
    """The words of a simple command without its leading assignments (`FOO=1 rm x`)."""
    heads = [_ASSIGNMENT.match(word[2]) is None for word in words]
    start = heads.index(True) if True in heads else len(words)
    return words[start:]


def operands(words: list[Token]) -> list[Token]:
    """Path operands of one simple command; empty when its verb is not judged.

    For `ln` only the last of two or more operands is a place written to: the words before it are
    link text, relative to the link, and a single operand is link text too.
    """
    names = command_words(words)
    if not names:
        return []
    verb = os.path.basename(names[0][2])
    if verb not in _VERBS or _foreign(verb, names[1:]):
        return []
    found = _paths(verb, names[1:])
    if verb != "ln":
        return found
    return found[-1:] if len(found) > 1 else []


def _foreign(verb: str, words: list[Token]) -> bool:
    """Does the step hold an option the verb's table does not hold?

    BSD `sed -i bak` gives the backup suffix as its own word: a word after a bare `-i`, other than
    an empty `''`, is judged as an option, which no table holds.
    """
    texts = [word[2] for word in words]
    options = [text for text in texts if text.startswith("-")]
    if not all(_VERBS[verb].fullmatch(text) for text in options):
        return True
    return _SUFFIX_AFTER_I.search(" ".join(texts)) is not None


def _paths(verb: str, words: list[Token]) -> list[Token]:
    """The words after the verb that name files: options, scripts and the chmod mode dropped.

    The word after each `-e` is a script; with none, the first positional word of sed is.
    """
    drop = int(verb in _SCRIPT_FIRST)
    found: list[Token] = []
    for word in words:
        script = word[2] in _SCRIPT_OPTIONS
        positional = _POSITIONAL.match(word[2]) is not None
        if positional and not drop:
            found.append(word)
        drop = 1 if script else max(drop - positional, 0)
    return found
