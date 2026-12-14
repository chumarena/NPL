// 5.4 XML-каталог книг -> HTML-страница (Groovy).
//
// XML-файл со списком элементов <book> разбирается встроенным XmlSlurper.
// Книги группируются по жанрам, внутри жанра сортируются (по году, названию
// или цене). HTML-страница генерируется через MarkupBuilder: оглавление по
// жанрам со ссылками-якорями, таблица на каждый жанр, итоги по жанру и общая
// сводка. CSS встроен в страницу, чтобы получился один самостоятельный файл.
//
// Запуск:
//   groovy catalog2html.groovy catalog.xml [-o catalog.html] [--sort title|year|price]

import groovy.xml.MarkupBuilder
import groovy.xml.XmlSlurper

// ---------------------------------------------------------------------------
// Аргументы
// ---------------------------------------------------------------------------

def usage() {
    System.err.println('Usage: groovy catalog2html.groovy <catalog.xml> [-o catalog.html] [--sort title|year|price]')
    System.exit(2)
}

String input = null
String output = 'catalog.html'
String sortBy = 'year'
def argList = args as List
for (int i = 0; i < argList.size(); i++) {
    switch (argList[i]) {
        case '-o': output = argList[++i] ?: usage(); break
        case '--sort': sortBy = argList[++i] ?: usage(); break
        default: if (input == null) input = argList[i] else usage()
    }
}
if (input == null || !(sortBy in ['title', 'year', 'price'])) usage()

// ---------------------------------------------------------------------------
// Разбор XML и проверка записей
// ---------------------------------------------------------------------------

def file = new File(input)
if (!file.exists()) {
    System.err.println("Error: file not found: $input")
    System.exit(1)
}

def catalog
try {
    def slurper = new XmlSlurper()
    // Своё сообщение об ошибке вместо стандартной печати "[Fatal Error]" парсером.
    slurper.setErrorHandler([warning: { e -> }, error: { e -> throw e }, fatalError: { e -> throw e }] as org.xml.sax.ErrorHandler)
    catalog = slurper.parse(file)
} catch (org.xml.sax.SAXParseException e) {
    System.err.println("XML error at line ${e.lineNumber}, column ${e.columnNumber}: ${e.message}")
    System.exit(1)
}

def books = []
def skipped = []
catalog.book.eachWithIndex { b, idx ->
    String id = b.@id.text() ?: "#${idx + 1}"
    def missing = ['title', 'author', 'year', 'genre', 'price'].findAll { b."$it".text().trim().isEmpty() }
    if (missing) {
        skipped << "book $id: missing ${missing.join(', ')}"
        return
    }
    def year = b.year.text().trim()
    def price = b.price.text().trim()
    if (!year.isInteger()) {
        skipped << "book $id: year '$year' is not a number"
        return
    }
    if (!price.isBigDecimal()) {
        skipped << "book $id: price '$price' is not a number"
        return
    }
    books << [
        id      : id,
        title   : b.title.text().trim(),
        authors : b.author.collect { it.text().trim() },      // авторов может быть несколько
        year    : year as int,
        genre   : b.genre.text().trim(),
        price   : price as BigDecimal,
        currency: b.price.@currency.text() ?: 'RUB',
        isbn    : b.isbn.text().trim() ?: null,               // необязательные поля
        rating  : b.rating.text().trim() ? b.rating.text().trim() as BigDecimal : null,
    ]
}
skipped.each { System.err.println("warning: $it - skipped") }

// ---------------------------------------------------------------------------
// Группировка и статистика
// ---------------------------------------------------------------------------

def comparator = [
    year : { a, b -> a.year <=> b.year ?: a.title <=> b.title },
    title: { a, b -> a.title <=> b.title },
    price: { a, b -> a.price <=> b.price ?: a.title <=> b.title },
][sortBy]

def byGenre = books.groupBy { it.genre }.sort { it.key }        // жанры по алфавиту
byGenre.each { genre, list -> list.sort(comparator) }

// Средняя цена считается отдельно по каждой валюте.
def avgPrices = { List list ->
    list.groupBy { it.currency }.collect { cur, items ->
        def avg = (items.sum { it.price } / items.size()).setScale(2, java.math.RoundingMode.HALF_UP)
        "$avg $cur"
    }.join(', ')
}

def anchors = [:]
byGenre.keySet().eachWithIndex { genre, i -> anchors[genre] = "genre-" + (i + 1) }
def anchor = { String genre -> anchors[genre] }

// ---------------------------------------------------------------------------
// Генерация HTML
// ---------------------------------------------------------------------------

def css = '''
body { font-family: Georgia, serif; margin: 2rem auto; max-width: 960px; color: #222; background: #fbfaf7; }
h1 { border-bottom: 3px solid #8b5e34; padding-bottom: .4rem; }
nav ul { columns: 2; }
table { border-collapse: collapse; width: 100%; margin-bottom: .5rem; }
th, td { border: 1px solid #d8cfc4; padding: .35rem .6rem; text-align: left; }
th { background: #efe6da; }
tr:nth-child(even) td { background: #f6f1ea; }
.num { text-align: right; white-space: nowrap; }
.totals { color: #555; font-size: .95rem; margin-bottom: 2rem; }
.summary { background: #efe6da; padding: 1rem 1.5rem; border-radius: 6px; }
'''

def writer = new StringWriter()
def html = new MarkupBuilder(writer)        // спецсимволы в тексте экранируются автоматически
html.doubleQuotes = true
writer << '<!DOCTYPE html>\n'
html.html(lang: 'en') {
    head {
        meta(charset: 'UTF-8')
        title(catalog.@name.text() ?: 'Book catalog')
        style { mkp.yieldUnescaped(css) }
    }
    body {
        h1(catalog.@name.text() ?: 'Book catalog')
        p("Generated from ${file.name}: ${books.size()} books in ${byGenre.size()} genres, sorted by $sortBy.")
        nav {
            h2('Genres')
            ul {
                byGenre.each { genre, list ->
                    li { a(href: '#' + anchor(genre), "$genre (${list.size()})") }
                }
            }
        }
        byGenre.each { genre, list ->
            h2(id: anchor(genre), genre)
            table {
                thead {
                    tr {
                        th('Title'); th('Author(s)'); th(class: 'num', 'Year')
                        th(class: 'num', 'Price'); th('ISBN'); th(class: 'num', 'Rating')
                    }
                }
                tbody {
                    list.each { bk ->
                        tr {
                            td(bk.title)
                            td(bk.authors.join(', '))
                            td(class: 'num', bk.year)
                            td(class: 'num', "${bk.price} ${bk.currency}")
                            td(bk.isbn ?: '\u2014')
                            td(class: 'num', bk.rating != null ? bk.rating : '\u2014')
                        }
                    }
                }
            }
            div(class: 'totals',
                "Books: ${list.size()}; average price: ${avgPrices(list)}; " +
                "years: ${list*.year.min()}\u2013${list*.year.max()}")
        }
        div(class: 'summary') {
            h2('Summary')
            ul {
                li("Books: ${books.size()} (skipped as invalid: ${skipped.size()})")
                li("Genres: ${byGenre.size()}")
                if (books) {
                    li("Average price: ${avgPrices(books)}")
                    li("Oldest: ${books.min { it.year }.title} (${books*.year.min()}), newest: ${books.max { it.year }.title} (${books*.year.max()})")
                }
            }
        }
    }
}

new File(output).setText(writer.toString(), 'UTF-8')
println "Written $output: ${books.size()} book(s), ${byGenre.size()} genre(s), ${skipped.size()} skipped"
