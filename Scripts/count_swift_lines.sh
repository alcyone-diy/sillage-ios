#!/usr/bin/env bash
#
#  count_swift_lines.sh
#  Alcyone Sillage
#
#  Counts the number of lines in each Swift file in the repository (or given paths).
#  By default, excludes tests and displays the top 20 longest files.
#
#  Usage:
#    ./Scripts/count_swift_lines.sh
#    ./Scripts/count_swift_lines.sh --tests-only
#    ./Scripts/count_swift_lines.sh --include-tests
#    ./Scripts/count_swift_lines.sh --all
#    ./Scripts/count_swift_lines.sh --min 1000
#    ./Scripts/count_swift_lines.sh --top 50
#    ./Scripts/count_swift_lines.sh --name --all Sillage/Core
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

exec /usr/bin/python3 - "$REPO_ROOT" "$@" <<'PY'
import argparse
import os
import sys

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
    default=0,
    metavar="N",
    help="Only include files with at least N lines.",
  )
  limit_group = parser.add_mutually_exclusive_group()
  limit_group.add_argument(
    "--top",
    type=positive_int,
    default=DEFAULT_TOP,
    metavar="N",
    help=f"Show only the first N files after sorting and filtering (default: {DEFAULT_TOP}).",
  )
  limit_group.add_argument(
    "-a",
    "--all",
    action="store_true",
    help="Show all matching files (disables the default top limit).",
  )
  tests_group = parser.add_mutually_exclusive_group()
  tests_group.add_argument(
    "--include-tests",
    action="store_true",
    help="Include test files and test directories (excluded by default).",
  )
  tests_group.add_argument(
    "--tests-only",
    action="store_true",
    help="Only include test files and test directories.",
  )
  parser.add_argument(
    "paths",
    nargs="*",
    help="Files or directories to scan (defaults to repository root).",
  )
  return parser.parse_args(argv)


def is_test_dir(name: str) -> bool:
  return name.endswith("Tests")


def is_ignored_dir(name: str, include_tests: bool) -> bool:
  if name in IGNORED_DIRS:
    return True
  if not include_tests and is_test_dir(name):
    return True
  return False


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


def display_path(path: str, repo_root: str) -> str:
  abs_path = os.path.abspath(path)
  try:
    rel = os.path.relpath(abs_path, repo_root)
  except ValueError:
    return abs_path
  if rel == ".." or rel.startswith(f"..{os.sep}"):
    return abs_path
  return rel


def collect_swift_files(
  targets: list[str],
  repo_root: str,
  include_tests: bool,
  tests_only: bool,
) -> list[str]:
  seen: set[str] = set()
  files: list[str] = []

  def add_file(candidate: str) -> None:
    real = os.path.realpath(candidate)
    if real not in seen:
      seen.add(real)
      files.append(candidate)

  for target in targets:
    if not os.path.exists(target):
      print(f"Error: path not found: {target}", file=sys.stderr)
      sys.exit(1)

    if os.path.isfile(target):
      if target.endswith(".swift"):
        if not tests_only or is_test_file(target, repo_root):
          add_file(target)
      continue

    target_include_tests = include_tests or tests_only or is_inside_test_dir(target, repo_root)

    for root, dirnames, filenames in os.walk(target):
      dirnames[:] = sorted(
        d for d in dirnames if not is_ignored_dir(d, target_include_tests)
      )
      for filename in sorted(filenames):
        if not filename.endswith(".swift"):
          continue
        full_path = os.path.join(root, filename)
        if tests_only:
          if not is_test_file(full_path, repo_root):
            continue
        elif not target_include_tests and filename.endswith("Tests.swift"):
          continue
        add_file(full_path)

  return files


def main() -> int:
  repo_root = os.path.abspath(sys.argv[1])
  args = parse_args(sys.argv[2:])
  targets = args.paths if args.paths else [repo_root]

  swift_files = collect_swift_files(targets, repo_root, args.include_tests, args.tests_only)

  entries: list[tuple[int, str]] = []
  for file_path in swift_files:
    lines = count_lines(file_path)
    if lines >= args.min_lines:
      entries.append((lines, display_path(file_path, repo_root)))

  if not entries:
    if args.min_lines > 0:
      print(f"No matching Swift files found (>= {args.min_lines} lines).")
    else:
      print("No matching Swift files found.")
    return 0

  if args.name:
    entries.sort(key=lambda item: item[1])
  elif args.asc:
    entries.sort(key=lambda item: (item[0], item[1]))
  else:
    entries.sort(key=lambda item: (-item[0], item[1]))

  total_files = len(entries)
  total_lines = sum(lines for lines, _ in entries)
  limit = None if args.all else args.top
  shown_entries = entries[:limit] if limit is not None else entries
  shown_lines = sum(lines for lines, _ in shown_entries)

  count_width = max(len(str(total_lines)), 5)
  for lines, rel_path in shown_entries:
    print(f"{lines:>{count_width}}  {rel_path}")

  separator_width = min(max((len(p) for _, p in shown_entries), default=20) + count_width + 2, 80)
  print("-" * separator_width)

  if limit is not None and len(shown_entries) < total_files:
    print(f"{shown_lines:>{count_width}}  Shown ({len(shown_entries)} of {total_files} files)")

  file_word = "file" if total_files == 1 else "files"
  if args.min_lines > 0:
    print(f"{total_lines:>{count_width}}  Total ({total_files} {file_word} >= {args.min_lines} lines)")
  else:
    print(f"{total_lines:>{count_width}}  Total ({total_files} {file_word})")

  return 0


if __name__ == "__main__":
  sys.exit(main())
PY
