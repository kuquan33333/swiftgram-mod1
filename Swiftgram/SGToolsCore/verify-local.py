#!/usr/bin/env python3
"""Offline Business Suite preflight. Does not build iOS or run Actions."""
import argparse
from collections import Counter
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

KEY = re.compile(r'^\s*"((?:BusinessTools|BusinessCRM)\.[^"\n]+)"\s*=', re.MULTILINE)

# All native Swift files modified by Business Suite at the handover checkpoint.
# Parse only: this does not resolve iOS modules or typecheck API signatures.
NATIVE_SOURCES = (
    'Swiftgram/SGProUI/Sources/SGProUI.swift',
    'Swiftgram/SGSettingsUI/Sources/SGSettingsController.swift',
    'Swiftgram/SGSimpleSettings/Sources/SimpleSettings.swift',
    'Swiftgram/SGStrings/Sources/LocalizationManager.swift',
    'submodules/AccountContext/Sources/AccountContext.swift',
    'submodules/SettingsUI/Sources/Themes/ThemeSettingsController.swift',
    'submodules/TelegramUI/Sources/AppDelegate.swift',
    'submodules/TelegramUI/Sources/ApplicationContext.swift',
    'submodules/TelegramUI/Sources/ChatController.swift',
    'submodules/TelegramUI/Sources/SGBusinessToolsController.swift',
    'submodules/TelegramUI/Sources/SGCRMPanel.swift',
    'submodules/TelegramUI/Sources/TelegramRootController.swift',
)


def check_strings(root):
    base = root / 'Swiftgram/SGStrings/Strings'
    tables = {}
    errors = []
    for language in ('en', 'vi'):
        content = (base / (language + '.lproj') / 'SGLocalizable.strings').read_text(encoding='utf-8-sig')
        counts = Counter(KEY.findall(content))
        if not counts:
            errors.append(f'{language}: no Business Suite keys found')
        errors.extend(f'{language}: duplicate {key}' for key, count in sorted(counts.items()) if count > 1)
        tables[language] = set(counts)
    for language, other in (('en', 'vi'), ('vi', 'en')):
        errors.extend(f'{language}: missing {key}' for key in sorted(tables[other] - tables[language]))
    ui = root / 'submodules/TelegramUI/Sources'
    controller = (ui / 'SGBusinessToolsController.swift').read_text(encoding='utf-8')
    panel = (ui / 'SGCRMPanel.swift').read_text(encoding='utf-8')
    calls = {'BusinessTools.' + key for key in re.findall(r'self\.text\("([^"]+)"\)', controller)}
    calls.update('BusinessCRM.' + key for key in re.findall(r'self\.crmText\("([^"]+)"\)', controller))
    calls.update('BusinessCRM.' + key for key in re.findall(r'\btext\("([^"]+)"\)', panel))
    settings = (root / 'Swiftgram/SGSettingsUI/Sources/SGSettingsController.swift').read_text(encoding='utf-8')
    calls.update(re.findall(r'\bi18n\(\s*"((?:BusinessTools|BusinessCRM)\.[^"\n]+)"', settings))
    for language in ('en', 'vi'):
        errors.extend(f'{language}: untranslated direct key {key}' for key in sorted(calls - tables[language]))
    if errors:
        raise ValueError('\n'.join(errors))
    print(f'PASS localization: {len(tables["en"])} unique keys per language; {len(calls)} direct keys checked', flush=True)
    print('Dynamic keys and translation quality require separate review.', flush=True)


def check_engine_compatibility(root):
    """Targeted regression checks for the known Codemagic #4 API errors, not a typecheck."""
    controller = root / 'submodules/TelegramUI/Sources/SGBusinessToolsController.swift'
    source = controller.read_text(encoding='utf-8')
    obsolete = (
        (r'\bmessage\.flags\.contains\(\.incoming\)', 'Use MessageFlags.Incoming (capital I)'),
        (r'\bPeerId\s*\(', 'Use EnginePeer.Id for stored peer IDs'),
        (r'handleIncomingMessage\(\s*_\s+message:\s*Message\b', 'Use EngineMessage'),
        (r'\bmessage\.author\s+as\?\s+TelegramUser\b', 'Match EnginePeer.user'),
        (r'case\s+let\s+\.group\(group\)|case\s+\.channel,\s*\.group:', 'Use EnginePeer.legacyGroup'),
        (r'self\.present\(share,\s*in:', 'Use native UIKit presentation for the export share sheet'),
        (r'toggleChannelJoinRequest[^\n]*\n\s*\|>\s*deliverOnMainQueue\)\.start\(completed:', 'Pass error before completed'),
    )
    errors = [f'{controller.name}: {hint}' for pattern, hint in obsolete if re.search(pattern, source)]
    if errors:
        raise ValueError('\n'.join(errors))
    print('PASS known Telegram API compatibility patterns (not iOS typecheck)', flush=True)


def run(root, static_only):
    check_strings(root)
    check_engine_compatibility(root)
    if static_only:
        return
    if not shutil.which('swift') or not shutil.which('swiftc'):
        raise RuntimeError('Swift toolchain is required for the full local preflight')
    for relative in NATIVE_SOURCES:
        print(f'Parsing {relative}', flush=True)
        subprocess.run(['swiftc', '-frontend', '-parse', str(root / relative)], check=True)
    print(f'PASS native source syntax parse ({len(NATIVE_SOURCES)} files; not iOS typecheck)', flush=True)
    core = root / 'Swiftgram/SGToolsCore'
    with tempfile.TemporaryDirectory(prefix='sgtools-preflight-') as directory:
        package = Path(directory)
        for folder in ('Sources', 'Tests'):
            src = core / folder
            if not list(src.rglob('*.swift')):
                raise ValueError(f'No Swift files in {src}')
            shutil.copytree(src, package / folder)
        (package / 'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "SGToolsPreflight", targets: [
    .target(name: "SGToolsCore", path: "Sources"),
    .testTarget(name: "SGToolsCoreTests", dependencies: ["SGToolsCore"], path: "Tests")
])
''', encoding='utf-8')
        subprocess.run(['swift', 'test', '--package-path', str(package), '-Xswiftc', '-warnings-as-errors'], check=True)
    print('PASS local core suite. Native iOS build/device QA remain separate.', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument('--static-only', action='store_true', help='Check Business Suite localization and known API compatibility patterns')
    args = parser.parse_args()
    try:
        run(args.repo.resolve(), args.static_only)
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
