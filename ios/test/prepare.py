from pathlib import Path
import struct
import sys
import zlib

tmp = Path(sys.argv[1])
source = Path(sys.argv[2]) if len(sys.argv) > 2 else Path('ios/ConsoleKit')
output = tmp / 'src'
fixtures = tmp / 'images'
output.mkdir(parents=True, exist_ok=True)
fixtures.mkdir(parents=True, exist_ok=True)
for name in ('Models.swift', 'Network.swift', 'GitHubClient.swift', 'Keychain.swift', 'Settings.swift', 'QQClient.swift', 'SendController.swift', 'LibraryModel.swift'):
    content = (source / name).read_text()
    if name == 'Network.swift':
        key = 'let configuration = URLSessionConfiguration.ephemeral'
        if content.count(key) != 1:
            raise SystemExit('URLSession configuration injection point changed')
        content = content.replace(key, key + '\n        configuration.protocolClasses = [StubURLProtocol.self]')
    if name == 'Settings.swift':
        key = 'FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory'
        if content.count(key) != 2:
            raise SystemExit('ledger and registry sandbox paths changed')
        content = content.replace(key, 'URL(fileURLWithPath: ProcessInfo.processInfo.environment["QQ50_TEST_SANDBOX"]!, isDirectory: true)')
    if name == 'LibraryModel.swift':
        key = 'FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory'
        if content.count(key) != 1:
            raise SystemExit('selection sandbox path changed')
        content = content.replace(key, 'URL(fileURLWithPath: ProcessInfo.processInfo.environment["QQ50_TEST_SANDBOX"]!, isDirectory: true)')
    if name == 'SendController.swift':
        key = 'private let pacing: UInt64 = 4_000_000_000'
        if content.count(key) != 1:
            raise SystemExit('rate limit pacing injection point changed')
        content = content.replace(key, 'private let pacing: UInt64 = 1_000_000')
    (output / name).write_text(content)

def chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)

def png(i: int) -> bytes:
    width = height = 8
    rows = b''.join(b'\x00' + bytes(channel for x in range(width) for channel in ((x * 17 + y * 31 + i * 13) % 256, (x * 23 + y * 11 + i * 7) % 256, (x * 7 + y * 19 + i * 29) % 256)) for y in range(height))
    header = struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b'')

fixtures = Path(sys.argv[1]) / 'images'
for index in range(1, 52):
    (fixtures / f'{index}.png').write_bytes(png(index))
print('Production network/business code copied. Test only substitutes URLProtocol, isolated files, 1ms pacing, and binary fixtures.')
