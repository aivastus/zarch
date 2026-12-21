#!/usr/bin/env python3
"""
Deterministic asset extractor for David Braben's Virus (1988, Amiga OCS).
Reads Virus.adf, extracts the AmigaDOS `virus` executable, verifies & decrunches
its ByteKiller payload (checksum == 0), and emits clean binary assets into assets/.
"""

import os
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ASSETS_DIR = ROOT / "assets"
WORK_DIR = ROOT / "work"
BASE_ADDR = 0x1000

DEFAULT_ADF_PATHS = [
    ROOT / "artifact" / "Virus.adf",
    Path.home() / "Downloads" / "Virus.adf",
]


def read_ofs_file(adf: bytes, hdr_blk: int) -> bytes:
    b = adf[hdr_blk * 512 : (hdr_blk + 1) * 512]
    size = struct.unpack(">I", b[324:328])[0]
    blk = struct.unpack(">I", b[16:20])[0]
    out = bytearray()
    while blk and len(out) < size:
        db = adf[blk * 512 : (blk + 1) * 512]
        dlen = struct.unpack(">I", db[12:16])[0]
        out.extend(db[24 : 24 + dlen])
        blk = struct.unpack(">I", db[16:20])[0]
    return bytes(out[:size])


def find_virus_exe_in_adf(adf: bytes) -> bytes:
    rb = adf[880 * 512 : 881 * 512]
    ht = struct.unpack(">72I", rb[24 : 24 + 72 * 4])
    for ptr in ht:
        while ptr:
            eb = adf[ptr * 512 : (ptr + 1) * 512]
            nl = eb[432]
            name = eb[433 : 433 + nl].decode("latin1", errors="replace").lower()
            if name == "virus":
                return read_ofs_file(adf, ptr)
            ptr = struct.unpack(">I", eb[496:500])[0]
    raise RuntimeError("Could not locate 'virus' executable in ADF root directory")


def decrunch_bytekiller(exe: bytes) -> bytes:
    # Hunk 0 starts at file offset 0x24; ByteKiller payload starts at hunk0 + 0x190
    hunk0 = exe[0x24 : 0x24 + 102608]
    off = 0x190
    crunched_len, uncrunched_len, checksum = struct.unpack(">3I", hunk0[off : off + 12])
    src = hunk0[off + 12 : off + 12 + crunched_len]
    pos = len(src)
    out = bytearray(uncrunched_len)
    dst = uncrunched_len
    d5 = checksum

    def read_long() -> int:
        nonlocal pos, d5
        pos -= 4
        v = struct.unpack(">I", src[pos : pos + 4])[0]
        d5 ^= v
        return v

    d0 = read_long()

    def get_bit() -> int:
        nonlocal d0
        carry = d0 & 1
        d0 >>= 1
        if d0 == 0:
            v = read_long()
            carry = v & 1
            d0 = (v >> 1) | 0x80000000
        return carry

    def get_bits(n: int) -> int:
        val = 0
        for _ in range(n):
            val = (val << 1) | get_bit()
        return val

    while dst > 0:
        if get_bit() == 0:
            if get_bit() == 0:
                cnt = get_bits(3) + 1
                for _ in range(cnt):
                    dst -= 1
                    out[dst] = get_bits(8)
            else:
                dist = get_bits(8)
                for _ in range(2):
                    dst -= 1
                    out[dst] = out[dst + dist]
        else:
            cmd = get_bits(2)
            if cmd < 2:
                dist_bits = 9 + cmd
                cnt = cmd + 3
                dist = get_bits(dist_bits)
                for _ in range(cnt):
                    dst -= 1
                    out[dst] = out[dst + dist]
            elif cmd == 3:
                cnt = get_bits(8) + 9
                for _ in range(cnt):
                    dst -= 1
                    out[dst] = get_bits(8)
            else:
                cnt = get_bits(8) + 1
                dist = get_bits(12)
                for _ in range(cnt):
                    dst -= 1
                    out[dst] = out[dst + dist]

    if dst != 0 or pos != 0 or d5 != 0:
        raise RuntimeError(f"ByteKiller verification failed: dst={dst}, pos={pos}, d5={d5:#x}")
    return bytes(out)


def decode_planar_320x200x4(raw: bytes) -> bytes:
    """Convert 4 non-interleaved 8000-byte Amiga bitplanes into 64,000 chunky 4-bit pixel indices."""
    out = bytearray(320 * 200)
    for y in range(200):
        row_off = y * 40
        out_row = y * 320
        for bx in range(40):
            p0 = raw[0x0000 + row_off + bx]
            p1 = raw[0x1F40 + row_off + bx]
            p2 = raw[0x3E80 + row_off + bx]
            p3 = raw[0x5DC0 + row_off + bx]
            base_x = out_row + bx * 8
            for bit in range(8):
                sh = 7 - bit
                c = (
                    ((p0 >> sh) & 1)
                    | (((p1 >> sh) & 1) << 1)
                    | (((p2 >> sh) & 1) << 2)
                    | (((p3 >> sh) & 1) << 3)
                )
                out[base_x + bit] = c
    return bytes(out)


def main() -> None:
    adf_path = None
    if len(sys.argv) > 1:
        adf_path = Path(sys.argv[1])
    else:
        for p in DEFAULT_ADF_PATHS:
            if p.exists():
                adf_path = p
                break
    if not adf_path or not adf_path.exists():
        sys.exit("Usage: extract_virus.py [path/to/Virus.adf]")

    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    WORK_DIR.mkdir(parents=True, exist_ok=True)

    adf = adf_path.read_bytes()
    exe = find_virus_exe_in_adf(adf)
    ram = decrunch_bytekiller(exe)
    (WORK_DIR / "virus_unpacked.bin").write_bytes(ram)

    def rd(addr: int, size: int) -> bytes:
        return ram[addr - BASE_ADDR : addr - BASE_ADDR + size]

    def r16(addr: int) -> int:
        return struct.unpack(">H", rd(addr, 2))[0]

    def r32(addr: int) -> int:
        return struct.unpack(">I", rd(addr, 4))[0]

    # 1. Title screen (320x200 chunky 4bpp indices, decoded from $4f908..$57607)
    title_chunky = decode_planar_320x200x4(rd(0x4F908, 32000))
    (ASSETS_DIR / "title_screen.bin").write_bytes(title_chunky)

    # 2. Palettes ($57608..$57847: 18 palettes x 16 RGB444 words -> little-endian u16)
    # 0: game full ($57608)
    # 1..3: dim/overlay ($57628, $57648, $57668)
    # 4..10: game fade out ($57688, $576a8, $576c8, $576e8, $57708, $57728, $57748 black)
    # 11..17: title palette + fades ($57768..$57847)
    pal_words = struct.unpack(">288H", rd(0x57608, 576))
    (ASSETS_DIR / "palettes.bin").write_bytes(struct.pack("<288H", *pal_words))

    # 3. Lookup tables (little-endian for native Zig)
    sin_lut = struct.unpack(">1024h", rd(0x4DBD0, 2048))
    atan_lut = struct.unpack(">128H", rd(0x4E3D0, 256))
    sqrt_lut = struct.unpack(">2048H", rd(0x4E4D0, 4096))
    (ASSETS_DIR / "sin_lut.bin").write_bytes(struct.pack("<1024h", *sin_lut))
    (ASSETS_DIR / "atan_lut.bin").write_bytes(struct.pack("<128H", *atan_lut))
    (ASSETS_DIR / "sqrt_lut.bin").write_bytes(struct.pack("<2048H", *sqrt_lut))

    # 4. Proportional bitmap font ($4f4d0..$4f907: 108 glyphs x 10 bytes)
    (ASSETS_DIR / "font.bin").write_bytes(rd(0x4F4D0, 1080))

    # 5. Launchpad tile color map ($657b4, 80 bytes) & infected terrain color table ($65578, 8 u16)
    (ASSETS_DIR / "launchpad_map.bin").write_bytes(rd(0x657B4, 80))
    virus_cols = struct.unpack(">8H", rd(0x65578, 16))
    (ASSETS_DIR / "virus_colors.bin").write_bytes(struct.pack("<8H", *virus_cols))

    # 6. All 43 3D Models + 64-entry Scenery Table ($65074)
    named_models = [
        ("debris", 0x4B548),
        ("mini_drone", 0x4B58E),
        ("lander", 0x4B638),
        ("water_beast", 0x4B73C),
        ("pest", 0x4C65E),
        ("mutant", 0x4C73A),
        ("super_mutant", 0x4C87A),
        ("seeder_fly", 0x4C9BA),
        ("seeder_land", 0x4CB5E),
        ("bomber", 0x4CD8A),
        ("virus_bomb", 0x4CE66),
        ("fighter", 0x4CF48),
        ("fighter_dmg", 0x4D088),
        ("radar_dish", 0x4D1C8),
        ("radar_base", 0x4D272),
        ("attractor", 0x4D30A),
        ("missile", 0x4D47C),
        ("mothership", 0x4D606),
        ("fish_r0", 0x4D7B8),
        ("fish_r1", 0x4D826),
        ("fish_l0", 0x4D894),
        ("fish_l1", 0x4D902),
    ]
    model_addrs = [addr for _, addr in named_models]
    addr_to_idx = {addr: i for i, addr in enumerate(model_addrs)}

    scenery_table = []
    for idx in range(64):
        p = r32(0x65074 + idx * 4)
        if 0x4B540 <= p < 0x4D970 and (idx & 0x0F) != 0:
            if p not in addr_to_idx:
                addr_to_idx[p] = len(model_addrs)
                model_addrs.append(p)
            scenery_table.append(addr_to_idx[p])
        else:
            scenery_table.append(0xFF)

    # Pack models into a compact binary container:
    # Header: u16 num_models, then num_models * u32 byte offsets into blob
    # Per model: u16 flags, u16 nverts, u16 nfaces, u16 pad,
    #            nverts * (i16 x, i16 y, i16 z),
    #            nfaces * (i16 nx, i16 ny, i16 nz, u8 v0, u8 v1, u8 v2, u8 color)
    model_blobs = []
    for a in model_addrs:
        flags, nv_m1, nf_m1, foff = struct.unpack(">4H", rd(a, 8))
        nv = nv_m1 + 1
        nf = nf_m1 + 1
        assert foff == 8 + nv * 6, f"Unexpected foff at {a:#x}: {foff} != {8+nv*6}"
        buf = bytearray(struct.pack("<HHHH", flags, nv, nf, 0))
        for vi in range(nv):
            vx, vy, vz = struct.unpack(">3h", rd(a + 8 + vi * 6, 6))
            buf.extend(struct.pack("<3h", vx, vy, vz))
        for fi in range(nf):
            fa = a + foff + fi * 22
            nx, ny, nz, p0, p1, p2, col = struct.unpack(">3h4I", rd(fa, 22))
            v0 = (p0 - 0x1104) // 8
            v1 = (p1 - 0x1104) // 8
            v2 = (p2 - 0x1104) // 8
            assert 0 <= v0 < nv and 0 <= v1 < nv and 0 <= v2 < nv
            assert 0 <= col < 24
            buf.extend(struct.pack("<3h4B", nx, ny, nz, v0, v1, v2, col))
        model_blobs.append(bytes(buf))

    hdr_size = 4 + len(model_blobs) * 4
    out_models = bytearray(struct.pack("<HH", len(model_blobs), 0))
    cur_off = hdr_size
    for blob in model_blobs:
        out_models.extend(struct.pack("<I", cur_off))
        cur_off += len(blob)
    for blob in model_blobs:
        out_models.extend(blob)
    (ASSETS_DIR / "models.bin").write_bytes(bytes(out_models))
    (ASSETS_DIR / "scenery_table.bin").write_bytes(bytes(scenery_table))

    # 7. Audio Waveforms (9 samples from $58458) & 56 SFX Descriptors ($5813e)
    waves_meta = []
    waves_pcm = bytearray()
    for i in range(9):
        ptr, wlen = struct.unpack(">IH", rd(0x58458 + i * 6, 6))
        blen = wlen * 2
        waves_meta.append((len(waves_pcm), blen))
        waves_pcm.extend(rd(ptr, blen))

    out_waves = bytearray(struct.pack("<I", len(waves_meta)))
    for off, blen in waves_meta:
        out_waves.extend(struct.pack("<II", off, blen))
    out_waves.extend(waves_pcm)
    (ASSETS_DIR / "audio_waves.bin").write_bytes(bytes(out_waves))

    out_sfx = bytearray()
    for i in range(56):
        p = r32(0x5813E + i * 4)
        w = struct.unpack(">9h", rd(p, 18))
        out_sfx.extend(struct.pack("<9h", *w))
    (ASSETS_DIR / "audio_sfx.bin").write_bytes(bytes(out_sfx))

    # 8. 16 Attack Wave Definitions ($61de4)
    # Enemy handler address -> compact enum ID:
    handler_to_kind = {
        0x62694: 0,  # Seeder
        0x62A00: 1,  # Pest / Drone
        0x62B60: 2,  # Mutant
        0x62F2A: 3,  # Fighter
        0x631FA: 4,  # Bomber
        0x633A4: 5,  # Attractor
        0x635A6: 6,  # Mothership
    }
    wave_blobs = []
    for wi in range(16):
        p = r32(0x61DE4 + wi * 4)
        groups = []
        while True:
            cnt = r32(p)
            if cnt == 0:
                break
            delay_start, delay_step, vel_shift, handler = struct.unpack(">4I", rd(p + 4, 16))
            groups.append((cnt, delay_start, delay_step, vel_shift, handler_to_kind[handler]))
            p += 20
        wb = bytearray(struct.pack("<H", len(groups)))
        for g in groups:
            wb.extend(struct.pack("<HHHHH", *g))
        wave_blobs.append(bytes(wb))

    out_waves_def = bytearray(struct.pack("<H", len(wave_blobs)))
    off = 2 + len(wave_blobs) * 2
    for wb in wave_blobs:
        out_waves_def.extend(struct.pack("<H", off))
        off += len(wb)
    for wb in wave_blobs:
        out_waves_def.extend(wb)
    (ASSETS_DIR / "waves.bin").write_bytes(bytes(out_waves_def))

    print(f"Extracted Virus assets from {adf_path} -> {ASSETS_DIR}")
    print(f"  title_screen.bin : {len(title_chunky):6d} bytes (320x200 4bpp)")
    print(f"  palettes.bin     : {len(pal_words)*2:6d} bytes (18 x 16 RGB444)")
    print(f"  models.bin       : {len(out_models):6d} bytes ({len(model_blobs)} 3D models)")
    print(f"  audio_waves.bin  : {len(out_waves):6d} bytes (9 PCM samples, {len(waves_pcm)} B PCM)")
    print(f"  audio_sfx.bin    : {len(out_sfx):6d} bytes (56 SFX descriptors)")
    print(f"  waves.bin        : {len(out_waves_def):6d} bytes (16 attack waves)")


if __name__ == "__main__":
    main()
