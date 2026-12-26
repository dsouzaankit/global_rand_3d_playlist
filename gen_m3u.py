"""Collect StreamTo3D .avs files into .\\avs and write playlist.m3u + playlist_potplayer.dpl.

Order: up to PREF_SUBSTR_MAX_CNT newest rand_combo clips first, then everything else (newest first).
"""

import os
import shutil
from pathlib import Path
from pprint import pprint

SCRIPT_DIR = Path(__file__).resolve().parent
SOURCE_DIR = Path(os.environ.get('ProgramData') or r'C:\ProgramData') / 'StreamTo3D'
AVS_DIR = SCRIPT_DIR / 'avs'
M3U_PATH = SCRIPT_DIR / 'playlist.m3u'
DPL_PATH = SCRIPT_DIR / 'playlist_potplayer.dpl'

PREF_SUBSTR = 'rand_combo.m'
PREF_SUBSTR_MAX_CNT = 30


def move_avs_files(source_dir: Path, dest_dir: Path) -> None:
    """Move every .avs under source_dir (recursively) into dest_dir."""
    dest_dir.mkdir(parents=True, exist_ok=True)
    if not source_dir.is_dir():
        print(f'StreamTo3D folder not found: {source_dir} (nothing to move)')
        return
    for file_path in source_dir.rglob('*.avs'):
        destination = dest_dir / file_path.name
        try:
            shutil.move(file_path, destination)
            print(f'Moved: {file_path} -> {destination}')
        except Exception as e:
            print(f'Error moving {file_path}: {e}')


def order_media_files(media_files, folder_path):
    """Newest rand_combo files (up to PREF_SUBSTR_MAX_CNT) first, then the rest; each group newest first."""
    mtime = {f: os.path.getmtime(os.path.join(folder_path, f)) for f in media_files}
    newest_first = sorted(media_files, key=lambda f: mtime[f], reverse=True)
    priority = [f for f in newest_first if PREF_SUBSTR in f][:PREF_SUBSTR_MAX_CNT]
    priority_set = set(priority)
    return priority + [f for f in newest_first if f not in priority_set]


def create_playlists(folder_path, m3u_path=M3U_PATH, dpl_path=DPL_PATH) -> None:
    """Write an M3U (for the orchestrator/other tooling) and a PotPlayer DPL (remembers play position)."""
    folder_path = str(folder_path)
    media_files = [f for f in os.listdir(folder_path) if f.endswith('.avs')]
    if not media_files:
        print(f'No avs files found in {folder_path}. Exiting!')
        return
    media_files = order_media_files(media_files, folder_path)
    pprint(media_files)

    with open(m3u_path, 'w', encoding='utf-8') as f:
        f.write('#EXTM3U\n')
        for media_file in media_files:
            f.write(f'{os.path.join(folder_path, media_file)}\n')
    print(f'Created M3U playlist file: {os.path.abspath(m3u_path)}')

    with open(dpl_path, 'w', encoding='utf-8') as f:
        f.write('DAUMPLAYLIST\nplayname=\ntopindex=0\nsaveplaypos=1\n')
        for idx, media_file in enumerate(media_files, start=1):
            f.write(f'{idx}*file*{os.path.join(folder_path, media_file)}\n')
            f.write(f'{idx}*title*{media_file}\n')
    print(f'Created PotPlayer DPL playlist file: {os.path.abspath(dpl_path)}')


def main() -> None:
    # Double-click can start with a different cwd; work beside this script.
    os.chdir(SCRIPT_DIR)
    print('Current working directory changed to:', os.getcwd())
    move_avs_files(SOURCE_DIR, AVS_DIR)
    # Relative folder on purpose: playlist entries stay .\avs\<name>.avs as before.
    create_playlists(r'.\avs')


if __name__ == '__main__':
    main()
