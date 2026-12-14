#!/usr/bin/perl
# 3.4 Проверка структуры центрального каталога ZIP (Perl).
#
# Утилита проверяет целостность структуры ZIP-архива без распаковки:
#   1. ищет запись End of Central Directory (EOCD, сигнатура 0x06054b50)
#      с конца файла в пределах последних 65 557 байт (22 байта записи +
#      комментарий архива длиной до 65 535 байт);
#   2. читает центральный каталог - записи с сигнатурой 0x02014b50;
#   3. для каждой записи переходит к локальному заголовку (0x04034b50)
#      и сверяет сигнатуру, имя и метод сжатия;
#   4. проверяет архив целиком: число записей, перекрытия данных,
#      повторяющиеся имена, опасные пути (../, абсолютные пути).
#
# Запуск:
#   perl zipcheck.pl archive.zip [-o report.txt]
# Код возврата: 0 - ошибок нет, 1 - найдены ошибки, 2 - не удалось проверить.

use strict;
use warnings;

my $EOCD_SIG    = 0x06054b50;
my $CENTRAL_SIG = 0x02014b50;
my $LOCAL_SIG   = 0x04034b50;
my $ZIP64_LOCATOR_SIG = 0x07064b50;

my %METHODS = (0 => 'stored', 8 => 'deflate', 9 => 'deflate64', 12 => 'bzip2', 14 => 'lzma', 93 => 'zstd', 99 => 'aes');

# ---------------------------------------------------------------------------
# Аргументы
# ---------------------------------------------------------------------------

my ($path, $report_path);
while (@ARGV) {
    my $arg = shift @ARGV;
    if ($arg eq '-o') { $report_path = shift @ARGV or die_usage(); }
    elsif (!defined $path) { $path = $arg; }
    else { die_usage(); }
}
die_usage() unless defined $path;

sub die_usage {
    print STDERR "Usage: perl zipcheck.pl <archive.zip> [-o report.txt]\n";
    exit 2;
}

# Весь вывод копится в @report: он печатается на экран и, если нужно, в файл.
my @report;
my ($errors, $warnings) = (0, 0);
sub out     { push @report, join('', @_) . "\n"; print @_, "\n"; }
sub problem {
    my ($level, $msg) = @_;
    $level eq 'ERROR' ? $errors++ : $warnings++;
    out("  [$level] $msg");
}

# ---------------------------------------------------------------------------
# Чтение двоичных данных
# ---------------------------------------------------------------------------

open(my $fh, '<', $path) or do { print STDERR "Error: cannot open $path: $!\n"; exit 2; };
binmode($fh);                      # двоичный режим: никаких преобразований \r\n
my $size = -s $fh;

# Читает $len байт со смещения $off; undef, если файл короче.
sub read_at {
    my ($off, $len) = @_;
    return undef if $off < 0 || $off + $len > $size;
    seek($fh, $off, 0) or return undef;
    my $buf = '';
    my $got = read($fh, $buf, $len);
    return (defined $got && $got == $len) ? $buf : undef;
}

# DOS-дата и время -> "ГГГГ-ММ-ДД ЧЧ:ММ:СС".
sub dos_datetime {
    my ($date, $time) = @_;
    return sprintf("%04d-%02d-%02d %02d:%02d:%02d",
        (($date >> 9) & 0x7f) + 1980, ($date >> 5) & 0x0f, $date & 0x1f,
        ($time >> 11) & 0x1f, ($time >> 5) & 0x3f, ($time & 0x1f) * 2);
}

out("Archive: $path ($size bytes)");

# ---------------------------------------------------------------------------
# 1. Поиск EOCD
# ---------------------------------------------------------------------------

my $tail_len = $size < 65557 ? $size : 65557;
my $tail = read_at($size - $tail_len, $tail_len);
unless (defined $tail && $tail_len >= 22) {
    problem('ERROR', "file is too small to be a ZIP archive");
    finish(1);
}

# Ищем сигнатуру с конца. Кандидат подходит, если длина комментария
# в записи совпадает с числом оставшихся до конца файла байт.
my $eocd_pos;
my $pos = length($tail) - 22;
while ($pos >= 0) {
    $pos = rindex($tail, pack('V', $EOCD_SIG), $pos);
    last if $pos < 0;
    my $comment_len = unpack('v', substr($tail, $pos + 20, 2));
    if ($pos + 22 + $comment_len == length($tail)) {
        $eocd_pos = $size - $tail_len + $pos;
        last;
    }
    $pos--;
}
unless (defined $eocd_pos) {
    problem('ERROR', "End of Central Directory record not found - this is not a ZIP archive or it is truncated");
    finish(1);
}

my ($sig, $disk, $cd_disk, $entries_disk, $entries_total, $cd_size, $cd_offset, $comment_len) =
    unpack('V v v v v V V v', read_at($eocd_pos, 22));
out(sprintf("EOCD at offset %d: %d entries, central directory %d bytes at offset %d, comment %d bytes",
    $eocd_pos, $entries_total, $cd_size, $cd_offset, $comment_len));

# ZIP64: признаки - локатор перед EOCD или "переполненные" значения полей.
my $locator = read_at($eocd_pos - 20, 4);
if ((defined $locator && unpack('V', $locator) == $ZIP64_LOCATOR_SIG)
    || $entries_total == 0xFFFF || $cd_offset == 0xFFFFFFFF || $cd_size == 0xFFFFFFFF) {
    problem('ERROR', "this is a ZIP64 archive - ZIP64 is not supported by this tool");
    finish(2);
}
if ($disk != 0 || $cd_disk != 0 || $entries_disk != $entries_total) {
    problem('WARNING', 'multi-volume (split) archive - only a single volume can be checked');
}
if ($cd_offset + $cd_size > $eocd_pos) {
    problem('ERROR', sprintf("central directory (offset %d + size %d) overlaps the EOCD record at %d",
        $cd_offset, $cd_size, $eocd_pos));
}

# ---------------------------------------------------------------------------
# 2-3. Центральный каталог и локальные заголовки
# ---------------------------------------------------------------------------

my @entries;
my $broken = 0;                    # разбор каталога прерван из-за ошибки
my $p = $cd_offset;
my $cd_end = $cd_offset + $cd_size;
while ($p < $cd_end) {
    my $hdr = read_at($p, 46);
    if (!defined $hdr) {
        problem('ERROR', "central directory entry at offset $p goes beyond the end of the file");
        $broken = 1;
        last;
    }
    my @f = unpack('V v v v v v v V V V v v v v v V V', $hdr);
    if ($f[0] != $CENTRAL_SIG) {
        problem('ERROR', sprintf("bad signature 0x%08x at offset %d (expected central directory entry 0x%08x)",
            $f[0], $p, $CENTRAL_SIG));
        $broken = 1;
        last;
    }
    my ($flags, $method, $time, $date, $crc, $csize, $usize, $name_len, $extra_len, $comm_len, $local_off) =
        @f[3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 16];
    my $name = read_at($p + 46, $name_len);
    if (!defined $name) {
        problem('ERROR', "file name of the entry at offset $p goes beyond the end of the file");
        $broken = 1;
        last;
    }
    push @entries, {
        name => $name, flags => $flags, method => $method, crc => $crc,
        csize => $csize, usize => $usize, local_off => $local_off,
        date => dos_datetime($date, $time), cd_pos => $p,
    };
    $p += 46 + $name_len + $extra_len + $comm_len;
}

if (!$broken && $p != $cd_end) {
    problem('WARNING', "central directory ends at offset $p, but EOCD says it ends at $cd_end");
}
if (@entries != $entries_total) {
    problem('ERROR', sprintf("EOCD declares %d entries, the central directory contains %d",
        $entries_total, scalar @entries));
}

# Таблица записей.
out('');
out(sprintf("%-3s %-32s %-9s %10s %10s %-8s %-19s", '#', 'Name', 'Method', 'Size', 'Packed', 'CRC-32', 'Modified'));
my $n = 0;
for my $e (@entries) {
    $n++;
    my $shown = length($e->{name}) > 32 ? '...' . substr($e->{name}, -29) : $e->{name};
    out(sprintf("%-3d %-32s %-9s %10d %10d %08x %s", $n, $shown,
        $METHODS{$e->{method}} // "m$e->{method}", $e->{usize}, $e->{csize}, $e->{crc}, $e->{date}));
}
out('');
out('Checks:');

# Сверка с локальными заголовками.
for my $e (@entries) {
    my $label = "'$e->{name}'";
    my $lh = read_at($e->{local_off}, 30);
    if (!defined $lh) {
        problem('ERROR', "$label: local header offset $e->{local_off} is outside the file");
        next;
    }
    my ($lsig, $lver, $lflags, $lmethod, $ltime, $ldate, $lcrc, $lcsize, $lusize, $lname_len, $lextra_len) =
        unpack('V v v v v v V V V v v', $lh);
    if ($lsig != $LOCAL_SIG) {
        problem('ERROR', sprintf("%s: no local header at offset %d (found 0x%08x)", $label, $e->{local_off}, $lsig));
        next;
    }
    my $lname = read_at($e->{local_off} + 30, $lname_len) // '';
    problem('ERROR', "$label: name in the local header differs ('$lname')") if $lname ne $e->{name};
    problem('ERROR', "$label: compression method differs: central $e->{method}, local $lmethod")
        if $lmethod != $e->{method};

    # Начало и конец сжатых данных записи.
    $e->{data_start} = $e->{local_off} + 30 + $lname_len + $lextra_len;
    $e->{data_end} = $e->{data_start} + $e->{csize};
    if ($e->{data_end} > $cd_offset) {
        problem('ERROR', "$label: data (ends at $e->{data_end}) runs into the central directory (starts at $cd_offset)");
    }
    problem('WARNING', "$label: entry is encrypted") if $e->{flags} & 1;
}

# Перекрытие областей данных: сортируем по началу и сравниваем соседей.
my @ranges = sort { $a->{local_off} <=> $b->{local_off} } grep { defined $_->{data_end} } @entries;
for my $i (1 .. $#ranges) {
    my ($prev, $cur) = @ranges[$i - 1, $i];
    if ($cur->{local_off} < $prev->{data_end}) {
        problem('ERROR', "'$cur->{name}' overlaps with '$prev->{name}' (offset $cur->{local_off} < $prev->{data_end})");
    }
}

# Повторяющиеся имена и опасные пути.
my %seen;
for my $e (@entries) {
    my $name = $e->{name};
    problem('WARNING', "duplicate entry name '$name'") if $seen{$name}++ == 1;
    if ($name =~ m{^[/\\]} || $name =~ m{^[A-Za-z]:}) {
        problem('WARNING', "'$name': absolute path - unpacking may write outside the target folder");
    }
    if ($name =~ m{(^|[/\\])\.\.([/\\]|$)}) {
        problem('WARNING', "'$name': contains '..' - path traversal (zip slip) risk");
    }
}

finish($errors ? 1 : 0);

# ---------------------------------------------------------------------------
# Итог
# ---------------------------------------------------------------------------

sub finish {
    my ($code) = @_;
    out('  no problems found') if $code == 0 && $warnings == 0;
    out('');
    out(sprintf("Result: %s (%d error(s), %d warning(s))",
        $code == 0 ? 'archive structure is OK' : $code == 1 ? 'archive is DAMAGED' : 'cannot check the archive',
        $errors, $warnings));
    if (defined $report_path) {
        if (open(my $rf, '>', $report_path)) {
            print $rf @report;
            close($rf);
            print "Report written to $report_path\n";
        } else {
            print STDERR "Error: cannot write $report_path: $!\n";
        }
    }
    exit $code;
}
