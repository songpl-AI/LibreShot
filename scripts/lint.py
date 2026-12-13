"""Local checks for source files and links in the working guides."""
from pathlib import Path
import re
import subprocess
from urllib.parse import unquote, urlsplit


def check_links(guide):
    for line, text in enumerate(guide.read_text().splitlines(), 1):
        for link in re.findall(r'\]\(([^)\s]+)\)', text):
            url = urlsplit(link)
            if url.scheme or url.netloc or not url.path:
                continue
            if not (guide.parent / unquote(url.path)).exists():
                raise SystemExit(f'{guide}:{line}: missing local link target {link}')


def main():
    names = subprocess.check_output(['git', 'ls-files', '-co', '--exclude-standard', '-z'])
    files = [Path(name) for name in names.decode().split('\0') if name and Path(name).is_file()]
    for path in files:
        if path.suffix == '.py':
            compile(path.read_bytes(), str(path), 'exec')
        elif path.suffix == '.sh':
            subprocess.run(['bash', '-n', path], check=True)
    guides = [Path(name) for name in ('AGENTS.md', 'LOOPS.md', 'README.md', 'README_EN.md', 'tests/README.md')]
    for path in [*guides, *Path('docs').glob('development*.md'), *Path('docs/operations').glob('*.md')]:
        check_links(path)
    plists = [p for p in files if p.suffix in ('.plist', '.pbxproj', '.entitlements') and p.parts[0] != 'build']
    subprocess.run(['plutil', '-lint', *plists], check=True)
    # Each standalone Swift script may contain its own top-level statements.
    swift = b''.join(bytes(p) + b'\0' for p in files if p.suffix == '.swift')
    subprocess.run(['xargs', '-0', '-P', '4', '-n', '1', 'xcrun', 'swiftc', '-frontend', '-parse'],
                   input=swift, check=True)


if __name__ == '__main__':
    main()
