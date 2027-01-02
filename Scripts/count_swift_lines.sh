#!/usr/bin/env bash
#
#  count_swift_lines.sh
#  Alcyone Sillage
#
#  Counts the number of lines in each Swift file in the repository (or given paths).
#  By default, displays the top 20 code files and top 20 test files with >= 800 lines separately.
#
#  Usage:
#    ./Scripts/count_swift_lines.sh
#    ./Scripts/count_swift_lines.sh --min 0
#    ./Scripts/count_swift_lines.sh --min 0 --all
#    ./Scripts/count_swift_lines.sh --code-only
#    ./Scripts/count_swift_lines.sh --tests-only
#    ./Scripts/count_swift_lines.sh --combined
#    ./Scripts/count_swift_lines.sh --min 1000
#    ./Scripts/count_swift_lines.sh --name --min 0 --all Sillage/Core
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

exec /usr/bin/python3 - "$REPO_ROOT" "$@" <<'PY'
import argparse
import os
import sys
from typing import Optional

DEFAULT_MIN_LINES = 800
DEFAULT_TOP = 20

IGNORED_DIRS = {
  ".git",
  ".build",
  "build",
  "DerivedData",
  ".derivedData",
  "Pods",
  "Carthage",
  ".swiftpm",
}


def non_negative_int(value: str) -> int:
  try:
    parsed = int(value)
  except ValueError as exc:
    raise argparse.ArgumentTypeError(f"invalid integer value: '{value}'") from exc
  if parsed < 0:
    raise argparse.ArgumentTypeError(f"value must be >= 0: '{value}'")
  return parsed


def positive_int(value: str) -> int:
  try:
    parsed = int(value)
  except ValueError as exc:
    raise argparse.ArgumentTypeError(f"invalid integer value: '{value}'") from exc
  if parsed <= 0:
    raise argparse.ArgumentTypeError(f"value must be > 0: '{value}'")
  return parsed


def parse_args(argv: list[str]) -> argparse.Namespace:
  parser = argparse.ArgumentParser(
    prog="count_swift_lines.sh",
    description="Count the number of lines per Swift (.swift) file.",
  )
  sort_group = parser.add_mutually_exclusive_group()
  sort_group.add_argument(
    "--desc",
    action="store_true",
    help="Sort by line count descending (default).",
  )
  sort_group.add_argument(
    "--asc",
    action="store_true",
    help="Sort by line count ascending.",
  )
  sort_group.add_argument(
    "--name",
    action="store_true",
    help="Sort alphabetically by file path.",
  )
  parser.add_argument(
    "--min",
    dest="min_lines",
    type=non_negative_int,
    default=DEFAULT_MIN_LINES,
    metavar="N",
    help=f"Only include files with at least N lines (default: {DEFAULT_MIN_LINES}; use 0 for all).",
  )
  limit_group = parser.add_mutually_exclusive_group()
  limit_group.add_argument(
    "--top",
    type=positive_int,
    default=DEFAULT_TOP,
    metavar="N",
    help=f"Show only the first N files per section after sorting and filtering (default: {DEFAULT_TOP}).",
  )
  limit_group.add_argument(
    "-a",
    "--all",
    action="store_true",
    help="Show all matching files (disables the default top limit).",
  )
  scope_group = parser.add_mutually_exclusive_group()
  scope_group.add_argument(
    "--code-only",
    action="store_true",
    help="Only include non-test Swift files.",
  )
  scope_group.add_argument(
    "--tests-only",
    action="store_true",
    help="Only include test files and test directories.",
  )
  scope_group.add_argument(
    "--combined",
    action="store_true",
    help="Merge code and test files into a single ranked list.",
  )
  parser.add_argument(
    "paths",
    nargs="*",
    help="Files or directories to scan (defaults to repository root).",
  )
  return parser.parse_args(argv)


def is_test_dir(name: str) -> bool:
  return name.endswith("Tests")


def is_ignored_dir(name: str, skip_tests: bool) -> bool:
  if name in IGNORED_DIRS:
    return True
  if skip_tests and is_test_dir(name):
    return True
  return False


def display_path(path: str, repo_root: str) -> str:
  abs_path = os.path.abspath(path)
  try:
    rel = os.path.relpath(abs_path, repo_root)
  except ValueError:
    return abs_path
  if rel == ".." or rel.startswith(f"..{os.sep}"):
    return abs_path
  return rel


def is_inside_test_dir(path: str, repo_root: str) -> bool:
  target = os.path.dirname(path) if os.path.isfile(path) else path
  rel = display_path(target, repo_root)
  return any(is_test_dir(part) for part in rel.split(os.sep) if part)


def is_test_file(path: str, repo_root: str) -> bool:
  return os.path.basename(path).endswith("Tests.swift") or is_inside_test_dir(path, repo_root)


def count_lines(path: str) -> int:
  with open(path, "rb") as handle:
    data = handle.read()
  if not data:
    return 0
  return data.count(b"\n") + (0 if data.endswith(b"\n") else 1)


def collect_swift_files(
  targets: list[str],
  repo_root: str,
  code_only: bool,
  tests_only: bool,
) -> tuple[list[str], list[str]]:
  seen: set[str] = set()
  code_files: list[str] = []
  test_files: list[str] = []

  def add_file(candidate: str) -> None:
    real = os.path.realpath(candidate)
    if real in seen:
      return
    seen.add(real)
    if is_test_file(candidate, repo_root):
      if not code_only:
        test_files.append(candidate)
    else:
      if not tests_only:
        code_files.append(candidate)

  for target in targets:
    if not os.path.exists(target):
      print(f"Error: path not found: {target}", file=sys.stderr)
      sys.exit(1)

    if os.path.isfile(target):
      if target.endswith(".swift"):
        add_file(target)
      continue

    if code_only and is_inside_test_dir(target, repo_root):
      continue

    for root, dirnames, filenames in os.walk(target):
      dirnames[:] = sorted(
        d for d in dirnames if not is_ignored_dir(d, code_only)
      )
      for filename in sorted(filenames):
        if filename.endswith(".swift"):
          add_file(os.path.join(root, filename))

  return code_files, test_files


def build_entries(
  file_paths: list[str],
  repo_root: str,
  args: argparse.Namespace,
) -> list[tuple[int, str]]:
  entries: list[tuple[int, str]] = []
  for file_path in file_paths:
    lines = count_lines(file_path)
    if lines >= args.min_lines:
      entries.append((lines, display_path(file_path, repo_root)))

  if args.name:
    entries.sort(key=lambda item: item[1])
  elif args.asc:
    entries.sort(key=lambda item: (item[0], item[1]))
  else:
    entries.sort(key=lambda item: (-item[0], item[1]))

  return entries


def empty_message(min_lines: int) -> str:
  if min_lines > 0:
    return f"No matching Swift files found (>= {min_lines} lines)."
  return "No matching Swift files found."


def print_table(
  entries: list[tuple[int, str]],
  limit: Optional[int],
  min_lines: int,
  count_width: int,
  title: Optional[str] = None,
) -> None:
  if title is not None:
    print(f"=== {title} ===")

  if not entries:
    print(empty_message(min_lines))
    return

  total_files = len(entries)
  total_lines = sum(lines for lines, _ in entries)
  shown_entries = entries[:limit] if limit is not None else entries
  shown_lines = sum(lines for lines, _ in shown_entries)

  for lines, rel_path in shown_entries:
    print(f"{lines:>{count_width}}  {rel_path}")

  separator_width = min(max((len(p) for _, p in shown_entries), default=20) + count_width + 2, 80)
  print("-" * separator_width)

  if limit is not None and len(shown_entries) < total_files:
    print(f"{shown_lines:>{count_width}}  Shown ({len(shown_entries)} of {total_files} files)")

  file_word = "file" if total_files == 1 else "files"
  if min_lines > 0:
    print(f"{total_lines:>{count_width}}  Total ({total_files} {file_word} >= {min_lines} lines)")
  else:
    print(f"{total_lines:>{count_width}}  Total ({total_files} {file_word})")


def main() -> int:
  repo_root = os.path.abspath(sys.argv[1])
  args = parse_args(sys.argv[2:])
  targets = args.paths if args.paths else [repo_root]
  limit = None if args.all else args.top

  code_files, test_files = collect_swift_files(
    targets,
    repo_root,
    args.code_only,
    args.tests_only,
  )

  if args.combined:
    entries = build_entries(code_files + test_files, repo_root, args)
    if not entries:
      print(empty_message(args.min_lines))
      return 0
    total_lines = sum(lines for lines, _ in entries)
    print_table(entries, limit, args.min_lines, max(len(str(total_lines)), 5))
    return 0

  if args.code_only or (code_files and not test_files):
    entries = build_entries(code_files, repo_root, args)
    if not entries:
      print(empty_message(args.min_lines))
      return 0
    total_lines = sum(lines for lines, _ in entries)
    print_table(entries, limit, args.min_lines, max(len(str(total_lines)), 5))
    return 0

  if args.tests_only or (test_files and not code_files):
    entries = build_entries(test_files, repo_root, args)
    if not entries:
      print(empty_message(args.min_lines))
      return 0
    total_lines = sum(lines for lines, _ in entries)
    print_table(entries, limit, args.min_lines, max(len(str(total_lines)), 5))
    return 0

  code_entries = build_entries(code_files, repo_root, args)
  test_entries = build_entries(test_files, repo_root, args)

  if not code_entries and not test_entries:
    print(empty_message(args.min_lines))
    return 0

  code_lines = sum(lines for lines, _ in code_entries)
  test_lines = sum(lines for lines, _ in test_entries)
  grand_total_lines = code_lines + test_lines
  grand_total_files = len(code_entries) + len(test_entries)
  count_width = max(len(str(grand_total_lines)), 5)

  print_table(code_entries, limit, args.min_lines, count_width, title="Code")
  print()
  print_table(test_entries, limit, args.min_lines, count_width, title="Tests")
  print()
  print("=" * 80)
  file_word = "file" if grand_total_files == 1 else "files"
  if args.min_lines > 0:
    print(
      f"{grand_total_lines:>{count_width}}  Grand Total ({grand_total_files} {file_word} >= {args.min_lines} lines: "
      f"{len(code_entries)} code, {len(test_entries)} tests)"
    )
  else:
    print(
      f"{grand_total_lines:>{count_width}}  Grand Total ({grand_total_files} {file_word}: "
      f"{len(code_entries)} code, {len(test_entries)} tests)"
    )

  return 0


if __name__ == "__main__":
  sys.exit(main())
PY
