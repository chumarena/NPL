//! 3.2 Анализ структуры ELF-файла (Zig).
//!
//! Утилита в духе `readelf -h -l -S`: читает исполняемый или объектный файл
//! формата ELF и выводит заголовок, таблицу заголовков программы (сегменты),
//! таблицу секций и первые символы из .symtab/.dynsym.
//! Всё разбирается вручную по смещениям, без модуля std.elf. Поддерживаются
//! 32- и 64-битные файлы с прямым (little-endian) и обратным (big-endian)
//! порядком байтов.
//!
//! Сборка и запуск (Zig 0.14):
//!   zig build-exe elfinfo.zig -O ReleaseSafe
//!   ./elfinfo samples/hello-x86_64 [-h] [-l] [-S] [-s N] [-o report.txt]
//! Без флагов -h/-l/-S/-s выводится всё (символов - первые 10).

const std = @import("std");

/// Ошибки разбора. Каждая превращается в понятное сообщение в main.
const ElfError = error{ NotElf, BadClass, BadEndian, Truncated, BadTable };

/// Разобранный заголовок ELF.
const Header = struct {
    is64: bool,
    big_endian: bool,
    osabi: u8,
    file_type: u16,
    machine: u16,
    version: u32,
    entry: u64,
    phoff: u64,
    shoff: u64,
    flags: u32,
    ehsize: u16,
    phentsize: u16,
    phnum: u16,
    shentsize: u16,
    shnum: u16,
    shstrndx: u16,
};

const Section = struct {
    name_off: u32,
    sh_type: u32,
    flags: u64,
    addr: u64,
    offset: u64,
    size: u64,
    link: u32,
    entsize: u64,
};

/// Чтение чисел нужной разрядности с нужным порядком байтов,
/// с проверкой выхода за границы файла.
const Reader = struct {
    data: []const u8,
    endian: std.builtin.Endian = .little,
    is64: bool = true,

    fn check(self: Reader, off: u64, len: u64) ElfError!usize {
        if (off > self.data.len or len > self.data.len - off) return error.Truncated;
        return @intCast(off);
    }

    fn int(self: Reader, comptime T: type, off: u64) ElfError!T {
        const n = @sizeOf(T);
        const o = try self.check(off, n);
        return std.mem.readInt(T, self.data[o..][0..n], self.endian);
    }

    /// Адрес/смещение/размер: 4 байта в 32-битном файле, 8 - в 64-битном.
    fn word(self: Reader, off64: u64, off32: u64) ElfError!u64 {
        return if (self.is64) try self.int(u64, off64) else try self.int(u32, off32);
    }

    /// Строка, оканчивающаяся нулём, из таблицы строк.
    fn cstr(self: Reader, table: Section, index: u32) ElfError![]const u8 {
        if (table.sh_type != 3 or index >= table.size) return error.BadTable;
        const start = try self.check(table.offset, table.size);
        const bytes = self.data[start + index .. start + @as(usize, @intCast(table.size))];
        const end = std.mem.indexOfScalar(u8, bytes, 0) orelse return error.BadTable;
        return bytes[0..end];
    }
};

fn parseHeader(data: []const u8) ElfError!Header {
    if (data.len < 16) return error.Truncated;
    if (!std.mem.eql(u8, data[0..4], "\x7fELF")) return error.NotElf;
    const is64 = switch (data[4]) {
        1 => false,
        2 => true,
        else => return error.BadClass,
    };
    const endian: std.builtin.Endian = switch (data[5]) {
        1 => .little,
        2 => .big,
        else => return error.BadEndian,
    };
    const r = Reader{ .data = data, .endian = endian, .is64 = is64 };
    // Смещения полей в 64- и 32-битном заголовке различаются после e_entry.
    return Header{
        .is64 = is64,
        .big_endian = endian == .big,
        .osabi = data[7],
        .file_type = try r.int(u16, 16),
        .machine = try r.int(u16, 18),
        .version = try r.int(u32, 20),
        .entry = try r.word(24, 24),
        .phoff = try r.word(32, 28),
        .shoff = try r.word(40, 32),
        .flags = try r.int(u32, if (is64) 48 else 36),
        .ehsize = try r.int(u16, if (is64) 52 else 40),
        .phentsize = try r.int(u16, if (is64) 54 else 42),
        .phnum = try r.int(u16, if (is64) 56 else 44),
        .shentsize = try r.int(u16, if (is64) 58 else 46),
        .shnum = try r.int(u16, if (is64) 60 else 48),
        .shstrndx = try r.int(u16, if (is64) 62 else 50),
    };
}

fn readSection(r: Reader, h: Header, index: usize) ElfError!Section {
    if (index >= h.shnum) return error.BadTable;
    const base = h.shoff + @as(u64, index) * h.shentsize;
    _ = try r.check(base, h.shentsize);
    return Section{
        .name_off = try r.int(u32, base + 0),
        .sh_type = try r.int(u32, base + 4),
        .flags = try r.word(base + 8, base + 8),
        .addr = try r.word(base + 16, base + 12),
        .offset = try r.word(base + 24, base + 16),
        .size = try r.word(base + 32, base + 20),
        .link = try r.int(u32, if (h.is64) base + 40 else base + 24),
        .entsize = try r.word(base + 56, base + 36),
    };
}

// ---------------------------------------------------------------------------
// Названия констант
// ---------------------------------------------------------------------------

fn typeName(t: u16) []const u8 {
    return switch (t) {
        0 => "NONE (no file type)",
        1 => "REL (relocatable object file)",
        2 => "EXEC (executable file)",
        3 => "DYN (shared object / position-independent executable)",
        4 => "CORE (core dump)",
        else => "unknown",
    };
}

fn machineName(m: u16) []const u8 {
    return switch (m) {
        2 => "SPARC",
        3 => "Intel 80386 (x86)",
        8 => "MIPS",
        20 => "PowerPC",
        21 => "PowerPC 64",
        40 => "ARM",
        42 => "SuperH",
        62 => "AMD x86-64",
        183 => "AArch64 (ARM 64-bit)",
        243 => "RISC-V",
        else => "unknown",
    };
}

fn segmentName(t: u32) []const u8 {
    return switch (t) {
        0 => "NULL",
        1 => "LOAD",
        2 => "DYNAMIC",
        3 => "INTERP",
        4 => "NOTE",
        5 => "SHLIB",
        6 => "PHDR",
        7 => "TLS",
        0x6474e550 => "GNU_EH_FRAME",
        0x6474e551 => "GNU_STACK",
        0x6474e552 => "GNU_RELRO",
        0x6474e553 => "GNU_PROPERTY",
        else => "OTHER",
    };
}

fn sectionTypeName(t: u32) []const u8 {
    return switch (t) {
        0 => "NULL",
        1 => "PROGBITS",
        2 => "SYMTAB",
        3 => "STRTAB",
        4 => "RELA",
        5 => "HASH",
        6 => "DYNAMIC",
        7 => "NOTE",
        8 => "NOBITS",
        9 => "REL",
        11 => "DYNSYM",
        14 => "INIT_ARRAY",
        15 => "FINI_ARRAY",
        17 => "GROUP",
        0x6ffffff6 => "GNU_HASH",
        0x6ffffffe => "VERNEED",
        0x6fffffff => "VERSYM",
        else => "OTHER",
    };
}

// ---------------------------------------------------------------------------
// Вывод (writer - стандартный вывод или файл)
// ---------------------------------------------------------------------------

fn printHeader(w: anytype, h: Header) !void {
    try w.print("ELF Header:\n", .{});
    try w.print("  Class:                    {s}\n", .{if (h.is64) "ELF64" else "ELF32"});
    try w.print("  Data:                     {s}\n", .{if (h.big_endian) "big-endian" else "little-endian"});
    try w.print("  OS/ABI:                   {d}\n", .{h.osabi});
    try w.print("  Type:                     {s}\n", .{typeName(h.file_type)});
    try w.print("  Machine:                  {s} ({d})\n", .{ machineName(h.machine), h.machine });
    try w.print("  Version:                  {d}\n", .{h.version});
    try w.print("  Entry point address:      0x{x}\n", .{h.entry});
    try w.print("  Program headers offset:   {d} (bytes into file)\n", .{h.phoff});
    try w.print("  Section headers offset:   {d} (bytes into file)\n", .{h.shoff});
    try w.print("  Flags:                    0x{x}\n", .{h.flags});
    try w.print("  Header size:              {d} bytes\n", .{h.ehsize});
    try w.print("  Program headers:          {d} x {d} bytes\n", .{ h.phnum, h.phentsize });
    try w.print("  Section headers:          {d} x {d} bytes\n", .{ h.shnum, h.shentsize });
    try w.print("  Section names index:      {d}\n\n", .{h.shstrndx});
}

fn printSegments(w: anytype, r: Reader, h: Header) !void {
    try w.print("Program Headers ({d}):\n", .{h.phnum});
    if (h.phnum == 0) {
        try w.print("  (none - typical for object files)\n\n", .{});
        return;
    }
    try w.print("  {s:<14} {s:<10} {s:<18} {s:<10} {s:<10} {s}\n", .{ "Type", "Offset", "VirtAddr", "FileSiz", "MemSiz", "Flg" });
    var i: usize = 0;
    while (i < h.phnum) : (i += 1) {
        const b = h.phoff + @as(u64, i) * h.phentsize;
        _ = try r.check(b, h.phentsize);
        const p_type = try r.int(u32, b);
        const p_flags = try r.int(u32, if (h.is64) b + 4 else b + 24);
        const offset = try r.word(b + 8, b + 4);
        const vaddr = try r.word(b + 16, b + 8);
        const filesz = try r.word(b + 32, b + 16);
        const memsz = try r.word(b + 40, b + 20);
        const flg = [3]u8{
            if (p_flags & 4 != 0) 'R' else ' ',
            if (p_flags & 2 != 0) 'W' else ' ',
            if (p_flags & 1 != 0) 'E' else ' ',
        };
        try w.print("  {s:<14} 0x{x:0>8} 0x{x:0>16} 0x{x:0>8} 0x{x:0>8} {s}\n", .{ segmentName(p_type), offset, vaddr, filesz, memsz, flg });
    }
    try w.print("\n", .{});
}

fn printSections(w: anytype, r: Reader, h: Header) !void {
    try w.print("Section Headers ({d}):\n", .{h.shnum});
    if (h.shnum == 0) {
        try w.print("  (none)\n\n", .{});
        return;
    }
    const strtab = if (h.shstrndx != 0) try readSection(r, h, h.shstrndx) else null;
    try w.print("  [Nr] {s:<20} {s:<12} {s:<18} {s:<10} {s:<10} {s}\n", .{ "Name", "Type", "Address", "Offset", "Size", "Flags" });
    var i: usize = 0;
    while (i < h.shnum) : (i += 1) {
        const s = try readSection(r, h, i);
        const name = if (strtab) |st| try r.cstr(st, s.name_off) else "?";
        var flags: [4]u8 = .{ ' ', ' ', ' ', ' ' };
        var n: usize = 0;
        if (s.flags & 0x1 != 0) {
            flags[n] = 'W';
            n += 1;
        }
        if (s.flags & 0x2 != 0) {
            flags[n] = 'A';
            n += 1;
        }
        if (s.flags & 0x4 != 0) {
            flags[n] = 'X';
            n += 1;
        }
        try w.print("  [{d:>2}] {s:<20} {s:<12} 0x{x:0>16} 0x{x:0>8} 0x{x:0>8} {s}\n", .{ i, name, sectionTypeName(s.sh_type), s.addr, s.offset, s.size, flags[0..n] });
    }
    try w.print("  Flags: W - write, A - alloc (loaded into memory), X - execute\n\n", .{});
}

fn printSymbols(w: anytype, r: Reader, h: Header, limit: usize) !void {
    var found = false;
    var i: usize = 0;
    while (i < h.shnum) : (i += 1) {
        const s = try readSection(r, h, i);
        if (s.sh_type != 2 and s.sh_type != 11) continue; // SYMTAB или DYNSYM
        found = true;
        const entsize: u64 = if (h.is64) 24 else 16;
        const count = s.size / entsize;
        const strtab = try readSection(r, h, s.link); // связанная таблица строк
        try w.print("Symbol table '{s}' ({d} entries), first {d}:\n", .{ if (s.sh_type == 2) ".symtab" else ".dynsym", count, @min(count, limit) });
        try w.print("  {s:>4} {s:<18} {s:>8} {s:<8} {s}\n", .{ "Num", "Value", "Size", "Type", "Name" });
        var k: u64 = 0;
        while (k < count and k < limit) : (k += 1) {
            const b = s.offset + k * entsize;
            const name_off = try r.int(u32, b);
            const value = try r.word(b + 8, b + 4);
            const size = try r.word(b + 16, b + 8);
            const info = try r.int(u8, if (h.is64) b + 4 else b + 12);
            const sym_type = switch (info & 0xf) {
                0 => "NOTYPE",
                1 => "OBJECT",
                2 => "FUNC",
                3 => "SECTION",
                4 => "FILE",
                else => "OTHER",
            };
            try w.print("  {d:>4} 0x{x:0>16} {d:>8} {s:<8} {s}\n", .{ k, value, size, sym_type, try r.cstr(strtab, name_off) });
        }
        try w.print("\n", .{});
    }
    if (!found) try w.print("No symbol tables (.symtab / .dynsym) in this file.\n\n", .{});
}

// ---------------------------------------------------------------------------
// main
// ---------------------------------------------------------------------------

const Options = struct {
    path: ?[]const u8 = null,
    header: bool = false,
    segments: bool = false,
    sections: bool = false,
    symbols: ?usize = null,
    output: ?[]const u8 = null,
};

fn usage() void {
    std.debug.print("Usage: elfinfo <file> [-h] [-l] [-S] [-s N] [-o report.txt]\n" ++
        "  -h  ELF header        -l  program headers (segments)\n" ++
        "  -S  section headers   -s N  first N symbols\n" ++
        "  -o  write the report to a file instead of the console\n", .{});
}

fn report(w: anytype, data: []const u8, opt: Options) !void {
    const h = try parseHeader(data);
    const r = Reader{ .data = data, .endian = if (h.big_endian) .big else .little, .is64 = h.is64 };
    // Таблицы должны помещаться в файл - иначе дальше разбирать нельзя.
    if (h.phnum > 0) _ = r.check(h.phoff, @as(u64, h.phnum) * h.phentsize) catch return error.BadTable;
    if (h.shnum > 0) _ = r.check(h.shoff, @as(u64, h.shnum) * h.shentsize) catch return error.BadTable;
    if (h.phnum > 0 and (h.phoff == 0 or h.phentsize < @as(u16, if (h.is64) 56 else 32))) return error.BadTable;
    if (h.shnum > 0 and (h.shoff == 0 or h.shentsize < @as(u16, if (h.is64) 64 else 40))) return error.BadTable;
    for (0..h.phnum) |i| {
        const b = h.phoff + i * h.phentsize;
        const size = try r.word(b + 32, b + 16);
        if (size != 0) _ = try r.check(try r.word(b + 8, b + 4), size);
    }
    const names = if (h.shstrndx != 0) try readSection(r, h, h.shstrndx) else null;
    for (0..h.shnum) |i| {
        const s = try readSection(r, h, i);
        if (s.sh_type != 8 and s.sh_type != 0) _ = try r.check(s.offset, s.size);
        if (names) |st| _ = try r.cstr(st, s.name_off);
        if (s.sh_type == 2 or s.sh_type == 11) {
            const width: u64 = if (h.is64) 24 else 16;
            if (s.entsize != width or s.size % width != 0) return error.BadTable;
            const strings = try readSection(r, h, s.link);
            if (strings.sh_type != 3) return error.BadTable;
            var pos: u64 = 0;
            while (pos < s.size) : (pos += width) {
                _ = try r.cstr(strings, try r.int(u32, s.offset + pos));
            }
        }
    }
    const all = !opt.header and !opt.segments and !opt.sections and opt.symbols == null;
    try w.print("File: {s} ({d} bytes)\n\n", .{ opt.path.?, data.len });
    if (all or opt.header) try printHeader(w, h);
    if (all or opt.segments) try printSegments(w, r, h);
    if (all or opt.sections) try printSections(w, r, h);
    if (all or opt.symbols != null) try printSymbols(w, r, h, opt.symbols orelse 10);
}

fn errorText(err: anyerror) []const u8 {
    return switch (err) {
        error.NotElf => "not an ELF file (no \\x7fELF signature at the beginning)",
        error.BadClass => "unknown ELF class (expected 32 or 64 bit)",
        error.BadEndian => "unknown byte order in the ELF header",
        error.Truncated => "the file is truncated: a field points beyond the end of the file",
        error.BadTable => "invalid ELF table, index or string offset",
        error.FileNotFound => "file not found",
        error.AccessDenied => "access denied",
        error.IsDir => "this is a directory",
        else => @errorName(err),
    };
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const args = try std.process.argsAlloc(alloc);
    defer std.process.argsFree(alloc, args);

    var opt = Options{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "-h")) {
            opt.header = true;
        } else if (std.mem.eql(u8, a, "-l")) {
            opt.segments = true;
        } else if (std.mem.eql(u8, a, "-S")) {
            opt.sections = true;
        } else if (std.mem.eql(u8, a, "-s") or std.mem.eql(u8, a, "-o")) {
            if (i + 1 >= args.len) {
                usage();
                std.process.exit(1);
            }
            i += 1;
            if (a[1] == 's') {
                opt.symbols = std.fmt.parseInt(usize, args[i], 10) catch {
                    std.debug.print("Error: -s expects a number, got '{s}'\n", .{args[i]});
                    std.process.exit(1);
                };
            } else {
                opt.output = args[i];
            }
        } else if (opt.path == null) {
            opt.path = a;
        } else {
            usage();
            std.process.exit(1);
        }
    }
    if (opt.path == null) {
        usage();
        std.process.exit(1);
    }

    const data = std.fs.cwd().readFileAlloc(alloc, opt.path.?, 512 * 1024 * 1024) catch |err| {
        std.debug.print("Error: cannot read '{s}': {s}\n", .{ opt.path.?, errorText(err) });
        std.process.exit(1);
    };
    defer alloc.free(data);

    // Отчёт сначала собирается в памяти: при ошибке разбора частичный отчёт не пишется.
    var buf = std.ArrayList(u8).init(alloc);
    defer buf.deinit();
    report(buf.writer(), data, opt) catch |err| {
        std.debug.print("Error: {s}: {s}\n", .{ opt.path.?, errorText(err) });
        std.process.exit(1);
    };

    if (opt.output) |out_path| {
        const file = std.fs.cwd().createFile(out_path, .{}) catch |err| {
            std.debug.print("Error: cannot create '{s}': {s}\n", .{ out_path, errorText(err) });
            std.process.exit(1);
        };
        defer file.close();
        try file.writeAll(buf.items);
        std.debug.print("Report written to {s}\n", .{out_path});
    } else {
        try std.io.getStdOut().writeAll(buf.items);
    }
}
