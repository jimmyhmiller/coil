# Test tooling for src/compiler/tests/diag-all.sh: remove the top-level (defn NAME ...)
# form from a Coil file, in place. Exits 1 when there is none.
import sys

path, name = sys.argv[1], sys.argv[2]
text = open(path).read()


def form_end(s, i):
    """The index just past the form opening at s[i] == '('."""
    depth = 0
    k = i
    while k < len(s):
        ch = s[k]
        if ch == '"':
            k += 1
            while k < len(s) and s[k] != '"':
                k += 2 if s[k] == '\\' else 1
        elif ch == ';':
            while k < len(s) and s[k] != '\n':
                k += 1
        elif ch == '#' and k + 1 < len(s) and s[k + 1] == '\\':
            k += 3
            continue
        elif ch == '(' or ch == '[':
            depth += 1
        elif ch == ')' or ch == ']':
            depth -= 1
            if depth == 0:
                return k + 1
        k += 1
    return len(s)


i = 0
while i < len(text):
    ch = text[i]
    if ch == ';':
        while i < len(text) and text[i] != '\n':
            i += 1
        continue
    if ch == '(':
        end = form_end(text, i)
        head = text[i + 1:end].split(None, 2)
        if len(head) >= 2 and head[0] in ('defn', 'defn*') and head[1] == name:
            open(path, 'w').write(text[:i] + text[end:])
            sys.exit(0)
        i = end
        continue
    i += 1
sys.exit(1)
