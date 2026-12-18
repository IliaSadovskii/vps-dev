#!/usr/bin/env python3
"""Замена и удаление ссылок по проверенной таблице. Запуск из корня проекта."""

import argparse
import difflib
import re
import subprocess
from collections import defaultdict
from pathlib import Path


# Отдельные номера без префикса могут быть данными. Допускаем их только
# как продолжение «Р1/2» или «Р1–3», и заменяем группу целиком.
ITEM = r"(?:[РД]|(?i:п\. +|решение +))[0-9]+"
REFERENCE = re.compile(
    rf"{ITEM}(?: *(?:[,;] *{ITEM}|[/–—-] *(?:{ITEM}|[0-9]+)))*"
)
NUMBERS = re.compile(r"Р[1-9][0-9]*(?:, Р[1-9][0-9]*)*")
SEE = re.compile(r"\bсм\. *$", re.IGNORECASE)


def remove_reference(left, right):
    """Снять также «см.» и обрамление одной ссылки в тексте комментария."""
    left = SEE.sub("", left)
    if left.rstrip().endswith("(") and right.lstrip().startswith(")"):
        prefix = left.rstrip()[:-1]
        if prefix and not prefix[-1].isspace():
            raise ValueError("скобки могут быть частью кода")
        left = SEE.sub("", prefix)
        right = right.lstrip()[1:]

    # Не оставляем пустую строку в кавычках (в частности, имя теста).
    a, b = left.rstrip(), right.lstrip()
    if not b or b[0] in ".,;:!?'\"`":
        a = a.rstrip(",;:").rstrip()
    if a and a[-1] in "'\"`" and b.startswith(a[-1]):
        raise ValueError("после удаления останутся пустые кавычки")
    if not a or a in ("//", "#", "*", "/*", "--"):
        if b.rstrip(" .;") in ("", "*/"):
            if a in ("//", "#", "--"):
                return ""
            raise ValueError("после удаления останется пустая строка или комментарий")
        return left + b
    if a.endswith((".", "!", "?")) and b.startswith("."):
        return a + b[1:]
    if not b or b[0] in ".,;:!?)]}'\"`" or right.startswith((" ", "\t")):
        return a + right
    return left + right


def edit_line(text, start, old, new):
    end = start + len(old)
    left, right = text[:start], text[end:]
    if text[start:end] != old or re.search(r"\w$", left) or re.match(r"\w", right):
        raise ValueError(f"нет целой ссылки «{old}»")
    if (re.search(rf"{ITEM} *[,;/–—-] *$", left, re.IGNORECASE)
            or re.match(rf" *([,;] *{ITEM}|[/–—-] *(?:{ITEM}|[0-9]+))", right, re.IGNORECASE)):
        raise ValueError("укажи группу ссылок целиком")
    if new == "-":
        return remove_reference(left, right)
    return left + new + right


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("table", type=Path, help="TSV по форме из SKILL.md")
    parser.add_argument("--apply", action="store_true", help="записать вместо показа диффа")
    args = parser.parse_args()
    paths = subprocess.check_output(["git", "ls-files", "-z"])
    tracked = set(paths.decode().split("\0"))
    edits = defaultdict(list)

    for index, row in enumerate(args.table.read_bytes().decode().split("\n"), 1):
        if not row:
            continue
        fields = row.rstrip("\r").split("\t")
        if len(fields) != 6:
            parser.error(f"TSV:{index}: нужно шесть колонок")
        source, path, line, column, old, new = fields
        if not REFERENCE.fullmatch(old):
            parser.error(f"TSV:{index}: «{old}» — не ссылка на решение")
        if not source or (not NUMBERS.fullmatch(new) and new != "-"):
            parser.error(f"TSV:{index}: нужен источник и точная замена")
        if not all(re.fullmatch(r"[1-9][0-9]*", part) for part in (line, column)):
            parser.error(f"TSV:{index}: строка и столбец считаются с единицы")
        file = Path(path)
        if path not in tracked or not file.is_file() or file.resolve() != file.absolute():
            parser.error(f"TSV:{index}: нужен обычный файл проекта под git — {path}")
        edits[file].append((int(line) - 1, int(column) - 1, old, new))

    # Сначала проверяем всю таблицу. Справа налево — координаты не сдвигаются,
    # а новый номер не попадает под следующую замену.
    changes = {}
    for file, entries in edits.items():
        before = file.read_bytes().decode().split("\n")
        after = before.copy()
        right = {}
        for line, start, old, new in sorted(entries, reverse=True):
            where = f"{file}:{line+1}:{start+1}"
            if line >= len(before):
                parser.error(f"{where}: строки нет")
            if start + len(old) > right.get(line, len(before[line])):
                parser.error(f"{where}: наложение или нет «{old}»")
            text = after[line]
            try:
                result = edit_line(text[:-1] if text.endswith("\r") else text, start, old, new)
            except ValueError as exc:
                parser.error(f"{where}: {exc}")
            after[line] = result + ("\r" if text.endswith("\r") else "")
            right[line] = start
        changes[file] = "\n".join(after)
        if not args.apply:
            for change in difflib.unified_diff(before, after, str(file), str(file), lineterm=""):
                print(change)

    if args.apply:
        for file, content in changes.items():
            file.write_bytes(content.encode())


if __name__ == "__main__":
    main()
