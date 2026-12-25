#!/usr/bin/env python3
import re
import sys

PROTECTED = re.compile(r"^(refs|heads)/|^(dev|main|master)$", re.I)
SAFE_GIT = {"add", "commit", "status", "diff", "log", "show", "rm", "mv", "push", "rev-parse", "ls-files"}
ELSEWHERE_GIT = SAFE_GIT | {"switch", "checkout", "fetch"}
BEFORE_GIT = (ELSEWHERE_GIT | {"pull", "worktree", "remote"}) - {"commit", "push"}
ASSIGNMENT = re.compile(r"^(\w+)=")
SHELL_SETTINGS = re.compile(r"^(GIT_\w*|PATH|CDPATH|IFS|ENV|BASH_ENV|SHELLOPTS|BASHOPTS)=")
UNKNOWN_EFFECT = {"cd", "pushd", "popd", "eval", "exec", "source", ".", "env", "command", "builtin", "xargs", "sudo", "time",
                  "nohup", "nice", "doas", "timeout", "parallel", "alias", "function", "trap", "bash", "sh", "zsh", "dash", "{", "}", "!", "if", "then", "else", "elif",
                  "fi", "for", "while", "until", "do", "done", "case", "esac", "coproc", "gh", "hub"}
OPERATORS = ("&&", "||", ";;", "|&", ";", "|", "&", "\n")
MESSAGE_HEREDOC = re.compile(r"\"\$\(cat <<\s*(['\"])(\w+)\1\n(?:(?!\2\n)[^\n]*\n)*\2\n\s*\)\"")


class Unreadable(Exception):
    pass


def tokens(text):
    out, word, started, heredocs, i = [], "", False, [], 0

    def flush():
        nonlocal word, started
        if started:
            out.append(("word", word))
        word, started = "", False

    while i < len(text):
        ch = text[i]
        if ch == "'":
            end = text.find("'", i + 1)
            if end < 0:
                raise Unreadable
            word, started, i = word + text[i + 1:end], True, end + 1
        elif ch == '"':
            i, started = i + 1, True
            while i < len(text) and text[i] != '"':
                if text[i] == "`" or text.startswith("$(", i):
                    raise Unreadable
                if text[i] == "\\" and i + 1 < len(text):
                    i += 1
                word, i = word + text[i], i + 1
            if i >= len(text):
                raise Unreadable
            i += 1
        elif ch == "\\":
            if text[i + 1:i + 2] != "\n":
                word, started = word + text[i + 1:i + 2], True
            i += 2
        elif ch in "(){}`" and not (ch in "{}" and started) or text.startswith(("$(", "$'", '$"'), i):
            raise Unreadable
        elif ch == "#" and not started:
            while i < len(text) and text[i] != "\n":
                i += 1
        elif ch in "<>" or text.startswith("&>", i):
            if word.isdigit():
                word, started = "", False
            flush()
            if text.startswith("<<", i) and not text.startswith("<<<", i):
                here = re.compile(r"<<(-?)[ \t]*(['\"]?)(\w+)\2(?=[\s;|&<>)]|\Z)").match(text, i)
                if not here:
                    raise Unreadable
                heredocs.append(here.groups())
                i = here.end()
                continue
            op = re.compile(r"&>>?|<<<|[<>]&\d|[<>]&-|>>|<>|>\||[<>]").match(text, i)
            i = op.end()
            if not re.search(r"&(\d|-)$", op.group()):
                out.append(("redirect", ""))
        elif ch in " \t":
            flush()
            i += 1
        else:
            op = next((o for o in OPERATORS if text.startswith(o, i)), None)
            if op is None:
                word, started, i = word + ch, True, i + 1
                continue
            flush()
            i += len(op)
            if op == "\n":
                for tabs, quote, mark in heredocs:
                    lead = "\t*" if tabs else ""
                    body = re.compile(rf"(?:[^\n]*\n)*?{lead}{mark}(?=\n|\Z)").match(text, i)
                    if not body or not quote and re.search(r"\\|`|\$\(", body.group()):
                        raise Unreadable
                    i = body.end()
                heredocs = []
                if out and out[-1][0] == "op":
                    continue
            out.append(("op", op))
    flush()
    if heredocs:
        raise Unreadable
    return out


def steps(text):
    found, joined, words, skip = [], "\n", [], False
    for kind, value in tokens(text) + [("op", "\n")]:
        if kind == "redirect":
            skip = True
        elif kind == "word":
            if not skip:
                words.append(value)
            skip = False
        else:
            if words:
                found.append((joined, words))
            joined, words, skip = value, [], False
    return found


def git_call(words):
    if words[0] != "git":
        return None
    where, i = None, 1
    while i < len(words) and words[i] in ("-C", "-c", "--no-pager"):
        if words[i] == "--no-pager":
            i += 1
            continue
        if i + 1 >= len(words):
            raise Unreadable
        if words[i] == "-C":
            if where is not None or "$" in words[i + 1]:
                raise Unreadable
            where = words[i + 1]
        elif not words[i + 1].startswith(("user.", "commit.", "core.quotepath")):
            raise Unreadable
        i += 2
    return (words[i] if i < len(words) else ""), where, words[i + 1:]


def new_branch(args, sub):
    flags = {"switch": ("-c", "--create"), "checkout": ("-b",)}[sub]
    rest = [a for a in args if a not in ("-q", "--quiet", "--no-track", "-t", "--track")]
    if len(rest) not in (2, 3) or rest[0] not in flags:
        return False
    return bool(re.fullmatch(r"\w[\w./-]*", rest[1])) and not PROTECTED.search(rest[1])


def harmless(sub, args, group):
    names = [a for a in args if not a.startswith("-")]
    if sub == "branch":
        return args == ["--show-current"]
    if sub == "restore":
        return "--staged" in args and all(a == "--staged" or not a.startswith("-") for a in args)
    if sub in ("fetch", "pull", "push") and any(":" in a or a == "." or a.startswith("+") for a in names):
        return False
    if sub == "push" and any(PROTECTED.search(a) or "$" in a for a in names) or sub == "push" and {"--all", "--mirror"} & set(args):
        return False
    return sub in group


def allowed(command):
    parts = []
    for joined, words in steps(MESSAGE_HEREDOC.sub('"message"', command)):
        plain = list(words)
        while plain and ASSIGNMENT.match(plain[0]):
            plain.pop(0)
        if any(SHELL_SETTINGS.match(w) for w in words):
            return False
        parts.append((joined, plain or ["true"], len(plain) != len(words) and bool(plain)))
    calls = [git_call(words) for _, words, _ in parts]
    commits = [i for i, c in enumerate(calls) if c and c[0] == "commit"]
    starts = [i for i, c in enumerate(calls) if c and c[0] in ("switch", "checkout") and new_branch(c[2], c[0])]
    if not commits or not starts or starts[0] > commits[0]:
        return False
    start, last = starts[0], commits[-1]
    if parts[start][0] not in ("\n", ";", "&&") or parts[start + 1][0] != "&&":
        return False
    if any(joined not in ("&&", "|") for joined, _, _ in parts[start + 1:last + 1]):
        return False
    if any(calls[i][1] != calls[start][1] or parts[i][2] for i in commits):
        return False
    for i, (_, words, _) in enumerate(parts):
        if i == start:
            continue
        if calls[i]:
            group = BEFORE_GIT if i < start else SAFE_GIT if i < last else ELSEWHERE_GIT
            if not harmless(calls[i][0], calls[i][2], group):
                return False
        elif any(re.search(r"(^|/)git$", w) for w in words) or "$" in words[0]:
            return False
        elif i > start and words[0] in UNKNOWN_EFFECT:
            return False
    return True


if __name__ == "__main__":
    try:
        sys.exit(0 if allowed(sys.stdin.read()) else 1)
    except Unreadable:
        sys.exit(1)
