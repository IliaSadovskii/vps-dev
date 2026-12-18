#!/usr/bin/env python3
"""Замена и удаление ссылок по проверенной таблице. Запуск из корня проекта."""

import argparse
import difflib
import re
import subprocess
from collections import defaultdict
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("table", type=Path, help="TSV по форме из SKILL.md")
    parser.add_argument("--apply", action="store_true", help="записать вместо показа диффа")
    args = parser.parse_args()
    paths = subprocess.check_output(["git", "ls-files", "-z"])
    tracked = set(paths.decode().split("\0"))
    edits = defaultdict(list)

    for index, row in enumerate(args.table.read_text(encoding="utf-8").splitlines(), 1):
        fields = row.split("\t")
        if len(fields) != 6:
            parser.error(f"TSV:{index}: нужно шесть колонок")
        source, path, line, column, old, new = fields
        numbers = re.fullmatch(r"Р[1-9][0-9]*(, Р[1-9][0-9]*)*", new)
        if not source or not re.search("[0-9]", old) or (not numbers and new != "-"):
            parser.error(f"TSV:{index}: нужен источник и точная замена")
        if not all(re.fullmatch(r"[1-9][0-9]*", part) for part in (line, column)):
            parser.error(f"TSV:{index}: строка и столбец считаются с единицы")
        file = Path(path)
        if path not in tracked or not file.is_file() or file.resolve() != file.absolute():
            parser.error(f"TSV:{index}: нужен обычный файл проекта под git — {path}")
        replacement = "" if new == "-" else new
        edits[file].append((int(line) - 1, int(column) - 1, old, replacement))

    # Сначала проверяем всю таблицу. Справа налево — координаты не сдвигаются,
    # а новый номер не попадает под следующую замену.
    changes = {}
    for file, entries in edits.items():
        before = file.read_bytes().decode().splitlines(keepends=True)
        after = before.copy()
        right = {}
        for line, start, old, new in sorted(entries, reverse=True):
            end = start + len(old)
            if line >= len(before):
                parser.error(f"{file}:{line+1}: строки нет")
            text = before[line]
            if (end > right.get(line, len(text)) or text[start:end] != old
                    or (start and text[start - 1].isalnum())
                    or text[end:end + 1].isalnum()):
                parser.error(f"{file}:{line+1}:{start+1}: наложение или нет «{old}»")
            after[line] = after[line][:start] + new + after[line][end:]
            right[line] = start
        changes[file] = after
        if not args.apply:
            diff = difflib.unified_diff(before, after, str(file), str(file))
            for change in diff:
                print(change.rstrip("\r\n"))

    if args.apply:
        for file, lines in changes.items():
            file.write_bytes("".join(lines).encode())


if __name__ == "__main__":
    main()
