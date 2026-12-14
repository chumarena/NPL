/**
 * 4.4 Сервер централизованного журнала событий (D).
 *
 * Несколько сервисов-источников отправляют события на центральный сервер,
 * который сохраняет их в общий журнал и отвечает на запросы.
 *
 * Формат события: <время ISO 8601> <источник> <уровень> <текст>,
 * уровень - DEBUG, INFO, WARN, ERROR или FATAL.
 *
 * Протокол (по строке на команду):
 *   EVENT <время> <источник> <уровень> <текст>  -> OK <номер> | ERR <причина>
 *   QUERY [level>=X] [source=S] [last=N]      -> строки "EV ..." и "END <число>"
 *   STATS                                    -> строки "ST <источник> <уровень> <число>" и "END"
 *   TAIL                                     -> подписка: сервер присылает "EV ..." для новых событий
 *
 * Режимы программы:
 *   logserver --server <port> [journal.log] [max bytes]
 *   logserver --emit <host> <port> <source> [count] [events per second]
 *   logserver --query <host> <port> ["QUERY level>=WARN source=auth last=50" | STATS | TAIL]
 *   logserver --check <journal.log>        проверка файлов журнала (включая ротированные)
 *
 * Сборка:  ldc2 -O logserver.d    (или dmd logserver.d)
 */
module logserver;

import core.sync.mutex : Mutex;
import core.thread : Thread;
import core.time : msecs;
import std.algorithm : countUntil, sort, startsWith;
import std.array : array, join, split;
import std.conv : to, ConvException;
import std.datetime.systime : Clock, SysTime;
import std.datetime.timezone : UTC;
import std.file : exists, getSize, rename, remove;
import std.format : format;
import std.random : uniform, Random, unpredictableSeed;
import std.socket;
import std.stdio;
import std.string : indexOf, strip, toUpper;

immutable string[] LEVELS = ["DEBUG", "INFO", "WARN", "ERROR", "FATAL"];

int levelIndex(string level)
{
    return cast(int) LEVELS.countUntil(level);
}

struct Event
{
    ulong seq;
    string time;
    string source;
    string level;
    string text;

    string toLine() const
    {
        return format("%d %s %s %s %s", seq, time, source, level, text);
    }
}

/// Разбор "<время> <источник> <уровень> <текст>". Возвращает текст ошибки или null.
string parseEvent(string s, out Event e)
{
    auto parts = s.strip.split(" ");
    if (parts.length < 4)
        return "expected: <time> <source> <level> <text>";
    // Проверяем календарную дату, время и смещение UTC.
    auto t = parts[0];
    try {
        if (t.length < 19 || t[10] != 'T') return "bad time, expected ISO 8601";
        SysTime.fromISOExtString(t);
    } catch (Exception) {
        return "bad time '" ~ t ~ "', expected ISO 8601 like 2026-11-23T10:15:30Z";
    }
    if (levelIndex(parts[2]) < 0)
        return "bad level '" ~ parts[2] ~ "', expected one of " ~ LEVELS.join(", ");
    e.time = t;
    e.source = parts[1];
    e.level = parts[2];
    e.text = parts[3 .. $].join(" ");
    return null;
}

// ---------------------------------------------------------------------------
// Сервер
// ---------------------------------------------------------------------------

/// Общее состояние сервера. Все поля защищены одним мьютексом.
class Journal
{
    private Mutex mutex;
    private File file;
    private string path;
    private ulong maxBytes;
    private ulong seq;
    private Event[] recent;              // последние события - индекс в памяти
    private enum RECENT_LIMIT = 1000;
    private ulong[string][string] stats; // stats[источник][уровень]
    private Socket[] tails;              // подписчики TAIL

    this(string path, ulong maxBytes)
    {
        mutex = new Mutex();
        this.path = path;
        this.maxBytes = maxBytes;
        file = File(path, "a");
    }

    /// Ротация: journal.log -> journal.log.1 -> journal.log.2 ... (хранится 5 старых файлов).
    private void rotateIfNeeded()
    {
        if (file.size < maxBytes)
            return;
        file.close();
        enum KEEP = 5;
        if (exists(format("%s.%d", path, KEEP)))
            remove(format("%s.%d", path, KEEP));
        foreach_reverse (i; 1 .. KEEP)
            if (exists(format("%s.%d", path, i)))
                rename(format("%s.%d", path, i), format("%s.%d", path, i + 1));
        rename(path, path ~ ".1");
        file = File(path, "a");
        writefln("Journal rotated (size limit %d bytes)", maxBytes);
    }

    /// Добавить событие: номер, запись в файл, индекс, рассылка подписчикам TAIL.
    ulong append(Event e)
    {
        mutex.lock();
        scope (exit) mutex.unlock();
        e.seq = ++seq;
        // Под мьютексом строки разных клиентов не перемешаются.
        file.writeln(e.toLine());
        file.flush();
        rotateIfNeeded();
        recent ~= e;
        if (recent.length > RECENT_LIMIT)
            recent = recent[$ - RECENT_LIMIT .. $].dup;
        stats[e.source][e.level]++;
        Socket[] alive;
        foreach (t; tails)
        {
            if (t.send("EV " ~ e.toLine() ~ "\n") > 0)
                alive ~= t;
        }
        tails = alive;
        return e.seq;
    }

    Event[] query(int minLevel, string source, size_t last)
    {
        mutex.lock();
        scope (exit) mutex.unlock();
        Event[] result;
        foreach (e; recent)
            if (levelIndex(e.level) >= minLevel && (source.length == 0 || e.source == source))
                result ~= e;
        if (result.length > last)
            result = result[$ - last .. $];
        return result.dup;
    }

    string[] statLines()
    {
        mutex.lock();
        scope (exit) mutex.unlock();
        string[] lines;
        foreach (src; stats.keys.sort)
            foreach (lvl; LEVELS)
                if (auto n = lvl in stats[src])
                    lines ~= format("ST %s %s %d", src, lvl, *n);
        return lines;
    }

    void addTail(Socket s)
    {
        mutex.lock();
        scope (exit) mutex.unlock();
        tails ~= s;
    }
}

/// Построчное чтение из сокета.
class LineReader
{
    private Socket sock;
    private char[] buf;

    this(Socket s) { sock = s; }

    /// Следующая строка без \r\n; null - соединение закрыто.
    string readLine()
    {
        while (true)
        {
            auto pos = buf.indexOf('\n');
            if (pos >= 0)
            {
                auto line = buf[0 .. pos].idup;
                buf = buf[pos + 1 .. $].dup;
                if (line.length && line[$ - 1] == '\r')
                    line = line[0 .. $ - 1];
                return line;
            }
            char[4096] chunk;
            auto n = sock.receive(chunk[]);
            if (n <= 0)
                return buf.length ? cast(string) buf.idup : null;
            buf ~= chunk[0 .. n];
        }
    }
}

void sendLine(Socket s, string line)
{
    s.send(line ~ "\n");
}

/// Обслуживание одного клиента (выполняется в отдельном потоке).
void serveClient(Socket client, Journal journal)
{
    auto reader = new LineReader(client);
    bool tailing = false;
    scope (exit)
    {
        if (!tailing)
            client.close();
    }
    for (string line = reader.readLine(); line !is null; line = reader.readLine())
    {
        line = line.strip;
        if (line.length == 0)
            continue;
        auto space = line.indexOf(' ');
        auto cmd = (space < 0 ? line : line[0 .. space]).toUpper;
        auto rest = space < 0 ? "" : line[space + 1 .. $];

        if (cmd == "EVENT")
        {
            Event e;
            auto err = parseEvent(rest, e);
            if (err !is null)
                client.sendLine("ERR " ~ err);   // соединение не рвётся, сервер продолжает работу
            else
                client.sendLine(format("OK %d", journal.append(e)));
        }
        else if (cmd == "QUERY")
        {
            int minLevel = 0;
            string source;
            size_t last = 50;
            string error;
            foreach (opt; rest.split(" "))
            {
                if (opt.length == 0)
                    continue;
                if (opt.startsWith("level>="))
                {
                    minLevel = levelIndex(opt[7 .. $].toUpper);
                    if (minLevel < 0)
                        error = "bad level in " ~ opt;
                }
                else if (opt.startsWith("source="))
                    source = opt[7 .. $];
                else if (opt.startsWith("last="))
                {
                    try
                        last = opt[5 .. $].to!size_t;
                    catch (ConvException)
                        error = "bad number in " ~ opt;
                }
                else
                    error = "unknown filter " ~ opt;
            }
            if (error.length)
            {
                client.sendLine("ERR " ~ error);
                continue;
            }
            auto events = journal.query(minLevel, source, last);
            foreach (e; events)
                client.sendLine("EV " ~ e.toLine());
            client.sendLine(format("END %d", events.length));
        }
        else if (cmd == "STATS")
        {
            foreach (l; journal.statLines())
                client.sendLine(l);
            client.sendLine("END");
        }
        else if (cmd == "TAIL")
        {
            client.sendLine("OK tailing new events");
            journal.addTail(client);
            tailing = true;
            // Дальше в этот сокет пишет только журнал; ждём закрытия соединения.
            while (reader.readLine() !is null) {}
            return;
        }
        else
            client.sendLine("ERR unknown command " ~ cmd ~ " (EVENT, QUERY, STATS, TAIL)");
    }
}

void runServer(ushort port, string path, ulong maxBytes)
{
    auto journal = new Journal(path, maxBytes);
    auto listener = new TcpSocket();
    listener.setOption(SocketOptionLevel.SOCKET, SocketOption.REUSEADDR, true);
    listener.bind(new InternetAddress(port));
    listener.listen(64);
    writefln("Log server on port %d, journal %s (rotation at %d bytes)", port, path, maxBytes);
    stdout.flush();
    while (true)
    {
        auto client = listener.accept();
        writefln("Connection from %s", client.remoteAddress);
        stdout.flush();
        // Отдельная функция создаёт поток: замыкание захватывает свою копию client.
        startClientThread(client, journal);
    }
}

void startClientThread(Socket client, Journal journal)
{
    auto t = new Thread({ serveClient(client, journal); });
    t.isDaemon = true;
    t.start();
}

// ---------------------------------------------------------------------------
// Клиенты
// ---------------------------------------------------------------------------

Socket connectTo(string host, ushort port)
{
    try
    {
        auto s = new TcpSocket();
        s.connect(new InternetAddress(host, port));
        return s;
    }
    catch (Exception e)
    {
        stderr.writefln("Cannot connect to %s:%d - %s", host, port, e.msg);
        import core.stdc.stdlib : exit;
        exit(2);
        assert(0);
    }
}

/// Генератор событий: имитирует сервис с событиями разных уровней.
void runEmitter(string host, ushort port, string source, int count, int rate)
{
    auto sock = connectTo(host, port);
    auto reader = new LineReader(sock);
    auto rnd = Random(unpredictableSeed);
    // Веса уровней: чаще INFO и DEBUG, реже ERROR и FATAL.
    immutable string[] pool = ["DEBUG", "DEBUG", "INFO", "INFO", "INFO", "INFO", "WARN", "WARN", "ERROR", "FATAL"];
    immutable string[] texts = ["request handled", "cache miss", "user logged in", "slow query detected",
        "connection reset", "retrying operation", "disk usage high", "payment declined", "config reloaded"];
    int ok = 0;
    foreach (i; 0 .. count)
    {
        auto level = pool[uniform(0, pool.length, rnd)];
        auto time = Clock.currTime(UTC()).toISOExtString()[0 .. 19] ~ "Z";
        sock.sendLine(format("EVENT %s %s %s %s #%d", time, source, level, texts[uniform(0, texts.length, rnd)], i + 1));
        auto answer = reader.readLine();
        if (answer is null)
        {
            writeln("Server closed the connection");
            break;
        }
        if (answer.startsWith("OK"))
            ok++;
        else
            writeln(answer);
        if (rate > 0)
            Thread.sleep((1000 / rate).msecs);
    }
    writefln("%s: sent %d event(s), accepted %d", source, count, ok);
    sock.close();
}

void runQuery(string host, ushort port, string command)
{
    auto sock = connectTo(host, port);
    auto reader = new LineReader(sock);

    void exchange(string cmd)
    {
        sock.sendLine(cmd);
        auto upper = cmd.strip.toUpper;
        for (auto line = reader.readLine(); line !is null; line = reader.readLine())
        {
            writeln(line);
            stdout.flush();
            if (line.startsWith("END") || line.startsWith("ERR"))
                break;
            if (upper == "TAIL" && line.startsWith("OK"))
                continue;     // TAIL: печатаем события, пока сервер не закроет соединение
        }
    }

    if (command.length)
        exchange(command);
    else
    {
        writeln("Interactive mode: QUERY [level>=X] [source=S] [last=N], STATS, TAIL; empty line to exit");
        for (string line = readln(); line !is null && line.strip.length; line = readln())
            exchange(line.strip);
    }
    sock.close();
}

/// Проверка журнала: строки разбираются, номера идут подряд, подсчёт по источникам и уровням.
void runCheck(string path)
{
    string[] files;
    foreach_reverse (i; 1 .. 6)
        if (exists(format("%s.%d", path, i)))
            files ~= format("%s.%d", path, i);
    if (exists(path))
        files ~= path;
    if (files.length == 0)
    {
        writeln("No journal files found for ", path);
        return;
    }
    ulong expected = 0, lines = 0, bad = 0, gaps = 0;
    ulong[string][string] counts;
    foreach (f; files)
    {
        foreach (line; File(f).byLineCopy)
        {
            lines++;
            auto sp = line.indexOf(' ');
            Event e;
            ulong seq;
            try
                seq = line[0 .. sp < 0 ? 0 : sp].to!ulong;
            catch (Exception)
            {
                bad++;
                continue;
            }
            if (sp < 0 || parseEvent(line[sp + 1 .. $], e) !is null)
            {
                bad++;
                continue;
            }
            if (expected != 0 && seq != expected + 1)
                gaps++;
            expected = seq;
            counts[e.source][e.level]++;
        }
    }
    writefln("Files: %s", files.join(", "));
    writefln("Lines: %d, malformed: %d, sequence gaps: %d", lines, bad, gaps);
    foreach (src; counts.keys.sort)
        foreach (lvl; LEVELS)
            if (auto n = lvl in counts[src])
                writefln("ST %s %s %d", src, lvl, *n);
    writeln(bad == 0 && gaps == 0 ? "Journal check: OK" : "Journal check: PROBLEMS FOUND");
}

void usage()
{
    writeln("Usage:");
    writeln("  logserver --server <port> [journal.log] [max bytes]");
    writeln("  logserver --emit <host> <port> <source> [count] [events per second]");
    writeln("  logserver --query <host> <port> [\"QUERY level>=WARN source=auth last=50\" | STATS | TAIL]");
    writeln("  logserver --check <journal.log>");
}

int main(string[] args)
{
    try
    {
        if (args.length >= 3 && args[1] == "--server")
            runServer(args[2].to!ushort, args.length > 3 ? args[3] : "journal.log",
                args.length > 4 ? args[4].to!ulong : 64 * 1024);
        else if (args.length >= 5 && args[1] == "--emit")
            runEmitter(args[2], args[3].to!ushort, args[4], args.length > 5 ? args[5].to!int : 50,
                args.length > 6 ? args[6].to!int : 10);
        else if (args.length >= 4 && args[1] == "--query")
            runQuery(args[2], args[3].to!ushort, args.length > 4 ? args[4 .. $].join(" ") : "");
        else if (args.length == 3 && args[1] == "--check")
            runCheck(args[2]);
        else
        {
            usage();
            return 1;
        }
    }
    catch (ConvException e)
    {
        stderr.writeln("Error: bad number in arguments - ", e.msg);
        return 1;
    }
    return 0;
}
