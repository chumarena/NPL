# 5.3 Конвертер vCard -> JSON (Ruby).
#
# Читает файл контактов .vcf (vCard 2.1, 3.0 и 4.0) и сохраняет контакты в JSON.
# Что умеет разбор:
#   - несколько контактов в одном файле (BEGIN:VCARD ... END:VCARD);
#   - развёртывание перенесённых строк (line unfolding): строка, начинающаяся
#     с пробела или табуляции, продолжает предыдущую;
#   - группы и параметры свойств: item1.TEL;TYPE=work,voice:...
#     и старую запись параметров без "=" (TEL;WORK;CELL:...);
#   - экранирование \, \; \n;
#   - структурированные свойства N и ADR -> объекты с именованными полями;
#   - кодировку QUOTED-PRINTABLE и параметр CHARSET (экспорт старых телефонов).
#
# Запуск:
#   ruby vcard2json.rb contacts.vcf [-o contacts.json] [--jcard]
# С флагом --jcard результат выводится в формате jCard (RFC 7095).

require 'json'

KNOWN = %w[BEGIN END VERSION FN N TEL EMAIL ADR ORG TITLE BDAY NOTE URL NICKNAME UID REV PRODID].freeze
N_FIELDS = %w[family given additional prefix suffix].freeze
ADR_FIELDS = %w[po_box extended street locality region postal_code country].freeze

Property = Struct.new(:group, :name, :params, :value, :line_no)

# ---------------------------------------------------------------------------
# Разбор строк
# ---------------------------------------------------------------------------

# Развёртывание перенесённых строк. Возвращает пары [строка, номер первой строки].
def unfold(text)
  logical = []
  text.split(/\r?\n/).each_with_index do |raw, i|
    if raw.start_with?(' ', "\t") && !logical.empty?
      logical.last[0] << raw[1..]                 # продолжение предыдущей строки
    elsif !logical.empty? && logical.last[0] =~ /QUOTED-PRINTABLE/i && logical.last[0].end_with?('=')
      logical.last[0].chomp!('=')                 # "мягкий" перенос quoted-printable
      logical.last[0] << raw
    else
      logical << [raw.dup, i + 1]
    end
  end
  logical.reject { |line, _| line.strip.empty? }
end

# Делит строку по разделителю, не считая экранированные (\;) и стоящие в кавычках.
def split_unescaped(str, sep)
  parts = ['']
  escaped = false
  quoted = false
  str.each_char do |c|
    if escaped
      parts.last << '\\' << c
      escaped = false
    elsif c == '\\'
      escaped = true
    elsif c == '"'
      quoted = !quoted
      parts.last << c
    elsif c == sep && !quoted
      parts << ''
    else
      parts.last << c
    end
  end
  parts
end

def unescape(s)
  s.gsub(/\\([\\,;nN])/) { %w[n N].include?($1) ? "\n" : $1 }
end

# "item1.TEL;TYPE=work,voice;PREF=1:+7 900 ..." -> Property
def parse_property(line, line_no)
  colon = split_unescaped(line, ':')
  raise ArgumentError, "line #{line_no}: no ':' in '#{line}'" if colon.size < 2

  head = colon.first
  value = line[(head.size + 1)..]
  name_part, *param_parts = split_unescaped(head, ';')
  group, name = name_part.include?('.') ? name_part.split('.', 2) : [nil, name_part]
  raise ArgumentError, "line #{line_no}: empty property name" if name.to_s.strip.empty?

  params = Hash.new { |h, k| h[k] = [] }
  param_parts.each do |p|
    key, val = p.split('=', 2)
    if val.nil?                                   # vCard 2.1: TEL;WORK;CELL
      params['TYPE'] << key.downcase
    else
      params[key.upcase].concat(val.delete('"').split(',').map { |v| key.casecmp?('TYPE') ? v.downcase : v })
    end
  end
  Property.new(group, name.upcase, params, decode(value, params), line_no)
end

# QUOTED-PRINTABLE и CHARSET -> строка UTF-8.
def decode(value, params)
  if params['ENCODING'].any? { |e| e.casecmp?('QUOTED-PRINTABLE') }
    value = value.unpack1('M')
    charset = params['CHARSET'].first || 'UTF-8'
    value = value.force_encoding(charset).encode('UTF-8', invalid: :replace, undef: :replace)
  end
  value.force_encoding('UTF-8')
end

# ---------------------------------------------------------------------------
# Сборка контактов
# ---------------------------------------------------------------------------

def structured(value, fields)
  parts = split_unescaped(value, ';').map { |p| unescape(p) }
  fields.each_with_index.to_h { |f, i| [f, parts[i].to_s] }.reject { |_, v| v.empty? }
end

def typed(prop)
  types = prop.params['TYPE'].reject { |t| t == 'internet' }
  entry = { 'value' => unescape(prop.value) }
  entry['type'] = types unless types.empty?
  entry
end

def build_contact(props, number, warnings)
  c = { 'version' => nil }
  props.each do |p|
    case p.name
    when 'VERSION' then c['version'] = p.value
    when 'FN' then c['full_name'] = unescape(p.value)
    when 'N' then c['name'] = structured(p.value, N_FIELDS)
    when 'TEL' then (c['phones'] ||= []) << typed(p)
    when 'EMAIL' then (c['emails'] ||= []) << typed(p)
    when 'ADR'
      adr = structured(p.value, ADR_FIELDS)
      types = p.params['TYPE']
      adr = { 'type' => types }.merge(adr) unless types.empty?
      (c['addresses'] ||= []) << adr
    when 'ORG' then c['org'] = split_unescaped(p.value, ';').map { |x| unescape(x) }.reject(&:empty?)
    when 'TITLE' then c['title'] = unescape(p.value)
    when 'BDAY' then c['birthday'] = p.value
    when 'NOTE' then c['note'] = unescape(p.value)
    when 'URL' then (c['urls'] ||= []) << unescape(p.value)
    when 'NICKNAME' then c['nicknames'] = split_unescaped(p.value, ',').map { |x| unescape(x) }
    when 'UID' then c['uid'] = p.value
    when 'REV', 'PRODID', 'BEGIN', 'END' then nil
    else
      # Неизвестное свойство сохраняется в extra с предупреждением.
      warnings << "contact ##{number}, line #{p.line_no}: unknown property #{p.name} kept in 'extra'"
      (c['extra'] ||= {})[p.name] = unescape(p.value)
    end
  end
  warnings << "contact ##{number}: no FN (formatted name) - required by the vCard standard" unless c['full_name']
  c.compact
end

# jCard (RFC 7095): ["vcard", [[имя, {параметры}, тип, значение...], ...]]
def to_jcard(props)
  entries = props.reject { |p| %w[BEGIN END].include?(p.name) }.map do |p|
    params = p.params.reject { |k, _| %w[ENCODING CHARSET VALUE].include?(k) }
                     .transform_keys(&:downcase)
                     .transform_values { |v| v.size == 1 ? v.first : v }
    params['group'] = p.group if p.group
    type = p.params.fetch('VALUE', []).first&.downcase
    type ||= case p.name
             when 'URL', 'UID', 'IMPP', 'GEO', 'SOURCE' then 'uri'
             when 'BDAY', 'ANNIVERSARY' then p.value.match?(/\A\d{4}-?\d{2}-?\d{2}\z/) ? 'date' : 'text'
             else 'text'
             end
    values = case p.name
             when 'N', 'ADR', 'ORG'
               [split_unescaped(p.value, ';').map do |part|
                 parts = split_unescaped(part, ',').map { |x| unescape(x) }
                 parts.length > 1 ? parts : parts.first.to_s
               end]
             when 'NICKNAME', 'CATEGORIES'
               split_unescaped(p.value, ',').map { |x| unescape(x) }
             else
               [unescape(p.value)]
             end
    if type == 'date'
      values[0] = values[0].sub(/\A(\d{4})(\d{2})(\d{2})\z/, '\1-\2-\3')
    end
    [p.name.downcase, params, type, *values]
  end
  ['vcard', entries]
end

def parse_file(text)
  cards = []
  current = nil
  errors = []
  unfold(text).each do |line, line_no|
    begin
      prop = parse_property(line, line_no)
    rescue ArgumentError => e
      errors << e.message
      next
    end
    if prop.name == 'BEGIN' && prop.value.casecmp?('VCARD')
      errors << "line #{line_no}: BEGIN:VCARD inside another card" if current
      current = []
    elsif prop.name == 'END' && prop.value.casecmp?('VCARD')
      if current
        cards << current
      else
        errors << "line #{line_no}: END:VCARD without BEGIN"
      end
      current = nil
    elsif current
      current << prop
    else
      errors << "line #{line_no}: property outside of BEGIN:VCARD ... END:VCARD"
    end
  end
  errors << 'the last card has no END:VCARD' if current
  [cards, errors]
end

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------

input = nil
output = nil
jcard = false
args = ARGV.dup
until args.empty?
  a = args.shift
  case a
  when '-o' then output = args.shift
  when '--jcard' then jcard = true
  else
    if input.nil? then input = a
    else abort('Usage: ruby vcard2json.rb <contacts.vcf> [-o out.json] [--jcard]')
    end
  end
end
abort('Usage: ruby vcard2json.rb <contacts.vcf> [-o out.json] [--jcard]') if input.nil?

begin
  text = File.binread(input).force_encoding('UTF-8')
rescue SystemCallError => e
  abort("Error: #{e.message}")
end
text = text.scrub('?') unless text.valid_encoding?
text = text.delete_prefix("﻿")                 # BOM, который пишут некоторые программы

cards, errors = parse_file(text)
warnings = []
result = if jcard
           cards.map { |props| to_jcard(props) }
         else
           cards.each_with_index.map { |props, i| build_contact(props, i + 1, warnings) }
         end

(errors + warnings).each { |m| warn "warning: #{m}" }
json = JSON.pretty_generate(result)
if output
  File.write(output, json + "\n", encoding: 'UTF-8')
  puts "Converted #{cards.size} contact(s) to #{output}"
else
  puts json
end
