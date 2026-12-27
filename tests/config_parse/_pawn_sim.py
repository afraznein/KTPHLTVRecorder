"""Runs this plugin's own function bodies, read out of the .sma, in Python.

Cut down from KTPMatchHandler's tests/config_parse/_pawn_sim.py. It interprets the
Pawn subset the match forwards and the /state check are written in: if/else, return,
`new`, assignment, ++/--, calls, && || ! ?: comparisons, arithmetic and &. Anything else
raises, so a handler that outgrows the subset fails here instead of being half-run.
Natives come from the test as a dict; an unknown one raises.
"""
from __future__ import annotations

import re

_TOKEN = re.compile(r"""
    (?P<ws>\s+)
  | (?P<str>"(?:\^.|[^"^])*")
  | (?P<tag>[A-Za-z_]\w*:(?=[A-Za-z_(]))
  | (?P<num>\d+)
  | (?P<id>[A-Za-z_]\w*)
  | (?P<op>&&|\|\||==|!=|<=|>=|\+\+|--|\+=|-=|[-+*/%!<>=?:(){}\[\],;&])
""", re.X)
_BINARY = {"||": 1, "&&": 2, "&": 3, "==": 4, "!=": 4, "<": 5, ">": 5, "<=": 5, ">=": 5,
           "+": 6, "-": 6, "*": 7, "/": 7, "%": 7}


def _strip_comments(text: str) -> str:
    return re.sub(r'("(?:\^.|[^"^\n])*")|//[^\n]*|/\*.*?\*/', lambda m: m.group(1) or " ", text, flags=re.S)


def _tokenize(text: str) -> list:
    toks, pos = [], 0
    while pos < len(text):
        m = _TOKEN.match(text, pos)
        if not m:
            raise SyntaxError(f"cannot lex {text[pos:pos + 30]!r}")
        pos, kind, val = m.end(), m.lastgroup, m.group()
        if kind == "str":
            val = re.sub(r"\^(.)", lambda e: "\n" if e.group(1) == "n" else e.group(1), val[1:-1])
        elif kind == "num":
            val = int(val)
        if kind not in ("ws", "tag"):
            toks.append((kind, val))
    return toks + [("eof", None)]


class _Parser:
    def __init__(self, text: str):
        self.toks, self.i = _tokenize(text), 0

    def at(self, op) -> bool:
        return self.toks[self.i] == ("op", op)

    def take(self, op=None):
        tok = self.toks[self.i]
        if op is not None and tok != ("op", op):
            raise SyntaxError(f"expected {op!r}, got {tok!r}")
        self.i += 1
        return tok

    def accept(self, op) -> bool:
        if self.at(op):
            self.i += 1
            return True
        return False

    def statement(self):
        kind, v = self.toks[self.i]
        if self.accept("{"):
            out = []
            while not self.accept("}"):
                out.append(self.statement())
            return ("block", out)
        if kind != "id":
            return self._expression_statement()
        if v == "if":
            self.take()
            self.take("(")
            cond = self.expr()
            self.take(")")
            then, other = self.statement(), None
            if self.toks[self.i] == ("id", "else"):
                self.take()
                other = self.statement()
            return ("if", cond, then, other)
        if v == "return":
            self.take()
            value = ("lit", 0) if self.at(";") else self.expr()
            self.take(";")
            return ("return", value)
        if v == "new":
            self.take()
            decls = []
            while True:
                name, init = self.take()[1], ("lit", 0)
                if self.accept("["):
                    while not self.accept("]"):
                        self.take()
                    init = ("lit", "")
                if self.accept("="):
                    init = self.expr()
                decls.append((name, init))
                if not self.accept(","):
                    break
            self.take(";")
            return ("new", decls)
        if v in ("for", "while", "do", "switch"):
            raise NotImplementedError(f"statement {v!r} is not simulated")
        return self._expression_statement()

    def _expression_statement(self):
        e = self.expr()
        self.take(";")
        return ("expr", e)

    def expr(self):
        left = self.binary(1)
        if self.accept("?"):
            a = self.expr()
            self.take(":")
            return ("cond", left, a, self.expr())
        for op in ("=", "+=", "-="):
            if self.accept(op):
                right = self.expr()
                return ("set", left, right if op == "=" else ("bin", op[0], left, right))
        return left

    def binary(self, level):
        left = self.unary()
        while self.toks[self.i][0] == "op" and _BINARY.get(self.toks[self.i][1], 0) >= level:
            op = self.take()[1]
            left = ("bin", op, left, self.binary(_BINARY[op] + 1))
        return left

    def unary(self):
        if self.accept("!"):
            return ("not", self.unary())
        if self.accept("-"):
            return ("bin", "-", ("lit", 0), self.unary())
        for op in ("++", "--"):
            if self.accept(op):
                target = self.unary()
                return ("set", target, ("bin", op[0], target, ("lit", 1)))
        kind, v = self.take()
        if kind in ("num", "str"):
            node = ("lit", v)
        elif kind == "id":
            node = ("lit", v == "true") if v in ("true", "false") else ("var", v)
        elif (kind, v) == ("op", "("):
            node = self.expr()
            self.take(")")
        else:
            raise SyntaxError(f"unexpected {v!r}")
        while True:
            if self.accept("("):
                args = []
                while not self.accept(")"):
                    args.append(self.expr())
                    self.accept(",")
                node = ("call", node[1], args)
            elif self.accept("["):
                node = ("index", node, self.expr())
                self.take("]")
            elif self.at("++") or self.at("--"):
                op = self.take()[1]
                return ("set", node, ("bin", op[0], node, ("lit", 1)))
            else:
                return node


class _Return(Exception):
    pass


def pawn_format(fmt: str, args) -> str:
    values = iter(args)
    return re.sub(r"%[ds]", lambda m: str(int(next(values)) if m.group() == "%d" else next(values)), fmt)


class Plugin:
    """Globals persist across calls, as they do across map changes in extension mode.

    Arrays hold a str, or a list of cells once an element is assigned. `outputs` names
    natives that write their first argument: they return the new value.
    """

    def __init__(self, source: str, natives: dict, outputs: dict):
        self.code = _strip_comments(source.replace("\r\n", "\n"))
        self.natives, self.outputs, self.functions = natives, outputs, {}
        self.g = {"EOS": 0}
        for m in re.finditer(r"^new (?:\w+:)?(g_\w+)(\[[^\]]*\])?", self.code, re.M):
            self.g[m.group(1)] = "" if m.group(2) else 0
        for m in re.finditer(r"^#define (\w+)\s+(\d+)\s*$", self.code, re.M):
            self.g[m.group(1)] = int(m.group(2))

    def _function(self, name):
        if name not in self.functions:
            m = re.search(rf"^(?:public|stock) (?:\w+:)?{name}\(([^)]*)\)\s*(?=\{{)", self.code, re.M)
            self.functions[name] = None
            if m:
                body = self.code[m.end():self.code.index("\n}\n", m.end()) + 2]
                params = [p.strip() for p in m.group(1).split(",") if p.strip()]
                names = [re.sub(r"^(?:const\s+)?&?(?:\w+:)?", "", p.split("=")[0]).split("[")[0].strip()
                         for p in params]
                refs = [i for i, p in enumerate(params) if p.startswith("&")]
                self.functions[name] = (names, _Parser(body).statement(), refs)
        return self.functions[name]

    def call(self, name, *args, write_back=None):
        if name in self.natives:
            return self.natives[name](*args)
        fn = self._function(name)
        if fn is None:
            raise NotImplementedError(f"{name}() is neither a stand-in nor a plugin function")
        # A callback may be sent more arguments than an older signature takes.
        local = dict.fromkeys(fn[0], 0)
        local.update(zip(fn[0], args))
        result = 0
        try:
            self._run(fn[1], local)
        except _Return as r:
            result = r.args[0]
        for i in fn[2] if write_back else ():
            write_back(i, local[fn[0][i]])
        return result

    def _run(self, node, local):
        kind = node[0]
        if kind == "block":
            for st in node[1]:
                self._run(st, local)
        elif kind == "if":
            branch = node[2] if self._eval(node[1], local) else node[3]
            if branch is not None:
                self._run(branch, local)
        elif kind == "return":
            raise _Return(self._eval(node[1], local))
        elif kind == "new":
            for name, init in node[1]:
                local[name] = self._eval(init, local)
        else:
            self._eval(node[1], local)

    def _store(self, target, value, local):
        if target[0] == "var":
            (local if target[1] in local else self.g)[target[1]] = value
            return value
        array, index = target[1], self._eval(target[2], local)
        cells = self._eval(array, local)
        if value == 0 and index == 0 and isinstance(cells, str):
            self._store(array, "", local)
            return value
        cells = [0] * 64 if isinstance(cells, str) else list(cells)
        cells[index] = value
        self._store(array, cells, local)
        return value

    def _eval(self, node, local):
        kind = node[0]
        if kind == "lit":
            return node[1]
        if kind == "var":
            scope = local if node[1] in local else self.g
            if node[1] not in scope:
                raise NameError(f"unknown symbol {node[1]!r}")
            return scope[node[1]]
        if kind == "not":
            return not self._eval(node[1], local)
        if kind == "cond":
            return self._eval(node[2] if self._eval(node[1], local) else node[3], local)
        if kind == "set":
            return self._store(node[1], self._eval(node[2], local), local)
        if kind == "index":
            base, i = self._eval(node[1], local), self._eval(node[2], local)
            if isinstance(base, list):
                return base[i]
            return ord(base[i]) if i < len(base) else 0
        if kind == "bin":
            op, a = node[1], self._eval(node[2], local)
            if op == "&&":
                return bool(a) and bool(self._eval(node[3], local))
            if op == "||":
                return bool(a) or bool(self._eval(node[3], local))
            b = self._eval(node[3], local)
            return {"==": lambda: a == b, "!=": lambda: a != b, "<": lambda: a < b, ">": lambda: a > b,
                    "<=": lambda: a <= b, ">=": lambda: a >= b, "+": lambda: a + b, "-": lambda: a - b,
                    "*": lambda: a * b, "/": lambda: a // b, "%": lambda: a % b, "&": lambda: int(a) & int(b)}[op]()
        if kind == "call":
            name, arg_nodes = node[1], node[2]
            if name in ("charsmax", "sizeof"):
                return 0
            args = [self._eval(a, local) for a in arg_nodes]
            if name in self.outputs:
                for slot, value in self.outputs[name](*args).items():
                    self._store(arg_nodes[slot], value, local)
                return 0
            return self.call(name, *args, write_back=lambda i, v: self._store(arg_nodes[i], v, local))
        raise NotImplementedError(kind)
