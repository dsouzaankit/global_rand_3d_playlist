"""Keep only the newest LATEST_N files in .\\avs and .\\op_logs, and the first LATEST_N lines of playlist.m3u."""

import os
import shutil
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
LATEST_N = 110  # approximates no. of lines in 2d_media_paths.txt


def retain_newest_files(directory_path, num_to_keep: int) -> None:
    """Delete all but the num_to_keep newest files (by mtime) in directory_path."""
    p = Path(directory_path)
    if not p.is_dir():
        print(f"Error: Directory not found at '{directory_path}'")
        return

    files = sorted(
        (entry for entry in p.iterdir() if entry.is_file()),
        key=lambda entry: entry.stat().st_mtime,
        reverse=True,
    )
    files_to_delete = files[num_to_keep:]
    if not files_to_delete:
        print(f'No files to delete. Total files: {len(files)}')
        return

    print(f'Found {len(files)} files. Deleting {len(files_to_delete)} older files...')
    for file_path in files_to_delete:
        try:
            file_path.unlink()
            print(f'  Deleted: {file_path.name}')
        except OSError as e:
            print(f'  Error deleting {file_path.name}: {e}')
    print(f'Cleanup complete. Total files remaining: {num_to_keep}')


def retain_top_n_lines(file_path: str, n: int) -> None:
    """Truncate file_path to its first n lines."""
    if not os.path.isfile(file_path):
        print(f"Error: File not found at '{file_path}'")
        return
    temp_file_path = file_path + '.temp'
    with open(file_path, 'r', encoding='utf-8') as f_in, open(temp_file_path, 'w', encoding='utf-8') as f_out:
        for i, line in enumerate(f_in):
            if i >= n:
                break
            f_out.write(line)
    shutil.move(temp_file_path, file_path)
    print(f'Truncated {file_path}! Retained newest {n} lines')


def main() -> None:
    os.chdir(SCRIPT_DIR)
    retain_newest_files('avs', LATEST_N)
    retain_newest_files('op_logs', LATEST_N)
    retain_top_n_lines('playlist.m3u', LATEST_N)


if __name__ == '__main__':
    main()
