#!/usr/bin/perl
# Вспомогательный скрипт для 3.4: намеренно портит ZIP-архив,
# чтобы проверить, что zipcheck.pl находит ошибки.
#
# Запуск:
#   perl corrupt_zip.pl <good.zip> <bad.zip> <mode>
# Режимы:
#   cdsig   - испортить сигнатуру первой записи центрального каталога
#   lsig    - испортить сигнатуру локального заголовка первого файла
#   offset  - записать неверное смещение локального заголовка во вторую запись
#   count   - увеличить на 1 число записей в EOCD
#   name    - изменить первую букву имени в центральном каталоге
#   truncate - обрезать архив посередине (EOCD пропадёт)

use strict;
use warnings;

my ($in, $out, $mode) = @ARGV;
die "Usage: perl corrupt_zip.pl <good.zip> <bad.zip> cdsig|lsig|offset|count|name|truncate\n"
    unless defined $mode;

open(my $fh, '<', $in) or die "cannot open $in: $!\n";
binmode($fh);
local $/;
my $data = <$fh>;
close($fh);

# EOCD - последнее вхождение сигнатуры (у тестовых архивов нет комментария).
my $eocd = rindex($data, pack('V', 0x06054b50));
die "EOCD not found in $in\n" if $eocd < 0;
my ($entries, $cd_size, $cd_offset) = unpack('v V V', substr($data, $eocd + 10, 10));

if ($mode eq 'cdsig') {
    substr($data, $cd_offset, 4) = 'XXXX';
} elsif ($mode eq 'lsig') {
    my $local = unpack('V', substr($data, $cd_offset + 42, 4));
    substr($data, $local, 4) = 'ZZZZ';
} elsif ($mode eq 'offset') {
    die "need at least 2 entries\n" if $entries < 2;
    my $len = 46 + unpack('v', substr($data, $cd_offset + 28, 2))
                 + unpack('v', substr($data, $cd_offset + 30, 2))
                 + unpack('v', substr($data, $cd_offset + 32, 2));
    substr($data, $cd_offset + $len + 42, 4) = pack('V', 7);   # указывает внутрь первого файла
} elsif ($mode eq 'count') {
    substr($data, $eocd + 8, 4) = pack('v v', $entries + 1, $entries + 1);
} elsif ($mode eq 'name') {
    substr($data, $cd_offset + 46, 1) = '#';
} elsif ($mode eq 'truncate') {
    $data = substr($data, 0, int(length($data) / 2));
} else {
    die "unknown mode '$mode'\n";
}

open(my $oh, '>', $out) or die "cannot write $out: $!\n";
binmode($oh);
print $oh $data;
close($oh);
print "Written $out (mode: $mode)\n";
