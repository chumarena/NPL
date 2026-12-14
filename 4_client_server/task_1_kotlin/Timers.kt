// 4.1 Сервер совместных таймеров (Kotlin).
//
// Сервер хранит именованные таймеры обратного отсчёта, которыми одновременно
// пользуются несколько клиентов. Время отсчитывает сервер (один планировщик
// ScheduledExecutorService на все таймеры), клиенты только показывают события.
// Каждое соединение обслуживается в отдельном потоке.
//
// Протокол - текстовый, построчный. Первая строка клиента: HELLO <имя>.
// Команды:
//   CREATE <имя> <секунды>   создать таймер (создатель сразу подписан)
//   JOIN <имя> / LEAVE <имя>  подписаться / отписаться
//   START | PAUSE | RESUME | RESET <имя>   управление (любой участник)
//   STATUS <имя>, LIST, HELP, QUIT
// Ответы: OK ... или ERR ...; события: EVENT <таймер> <текст>.
//
// Запуск:
//   kotlinc Timers.kt -include-runtime -d timers.jar
//   java -jar timers.jar server 9000
//   java -jar timers.jar client 127.0.0.1 9000 alice

import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.PrintWriter
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

// ---------------------------------------------------------------------------
// Сервер
// ---------------------------------------------------------------------------

enum class TimerState { READY, RUNNING, PAUSED, FINISHED }

/** Подключённый клиент. Запись в сокет синхронизирована: в неё пишут и
 *  поток клиента (ответы), и поток планировщика (события). */
class Session(val socket: Socket) {
    var name: String = "?"
    private val out = PrintWriter(socket.getOutputStream(), true)
    fun send(line: String) = synchronized(this) { out.println(line) }
}

class SharedTimer(val name: String, val durationMs: Long, val owner: String) {
    var state = TimerState.READY
    var remainingMs = durationMs          // остаток на момент последнего запуска/паузы
    var startedAtNanos = 0L               // когда таймер был (пере)запущен
    var lastAnnouncedSec = -1L            // последний секундный рубеж, о котором сообщили
    val participants = mutableSetOf<Session>()

    fun remainingNow(): Long =
        if (state == TimerState.RUNNING)
            maxOf(0L, remainingMs - (System.nanoTime() - startedAtNanos) / 1_000_000)
        else remainingMs
}

fun fmt(ms: Long): String {
    val s = (ms + 999) / 1000            // округляем вверх: 0.4 с показываем как 0:01
    return "%d:%02d".format(s / 60, s % 60)
}

class TimerServer(private val port: Int, private val tickEverySec: Int) {
    // Общая блокировка для всех таймеров: операции короткие, одной достаточно.
    private val lock = Any()
    private val timers = LinkedHashMap<String, SharedTimer>()
    private val sessions = ConcurrentHashMap.newKeySet<Session>()
    private val scheduler = Executors.newSingleThreadScheduledExecutor()

    fun run() {
        // Планировщик 5 раз в секунду проверяет запущенные таймеры.
        scheduler.scheduleAtFixedRate({ tick() }, 200, 200, TimeUnit.MILLISECONDS)
        ServerSocket(port).use { server ->
            println("Timer server listening on port $port (TICK every $tickEverySec s)")
            while (true) {
                val socket = server.accept()
                thread(isDaemon = true) { serve(Session(socket)) }
            }
        }
    }

    private fun broadcast(t: SharedTimer, text: String) {
        for (s in t.participants) s.send("EVENT ${t.name} $text")
    }

    private fun tick() = synchronized(lock) {
        for (t in timers.values) {
            if (t.state != TimerState.RUNNING) continue
            val left = t.remainingNow()
            if (left == 0L) {
                t.state = TimerState.FINISHED
                t.remainingMs = 0
                broadcast(t, "FINISHED")
                continue
            }
            val sec = (left + 999) / 1000
            // TICK раз в tickEverySec секунд и каждую секунду в конце отсчёта.
            if (sec != t.lastAnnouncedSec && (sec % tickEverySec == 0L || sec <= 3)) {
                t.lastAnnouncedSec = sec
                broadcast(t, "TICK ${fmt(left)}")
            }
        }
    }

    private fun serve(s: Session) {
        sessions.add(s)
        val input = BufferedReader(InputStreamReader(s.socket.getInputStream()))
        try {
            s.send("OK Welcome to the timer server. Introduce yourself: HELLO <name>")
            while (true) {
                val line = input.readLine() ?: break
                if (line.isBlank()) continue
                if (!handle(s, line.trim())) break
            }
        } catch (_: SocketException) {
            // клиент оборвал соединение
        } finally {
            disconnect(s)
        }
    }

    private fun disconnect(s: Session) {
        sessions.remove(s)
        synchronized(lock) {
            // Таймеры продолжают работать, просто без этого участника.
            for (t in timers.values) {
                if (t.participants.remove(s)) broadcast(t, "LEFT ${s.name} (disconnected)")
            }
        }
        runCatching { s.socket.close() }
        println("Client ${s.name} disconnected")
    }

    /** Обработка одной команды. false - клиент вышел. */
    private fun handle(s: Session, line: String): Boolean {
        val parts = line.split(Regex("\\s+"))
        val cmd = parts[0].uppercase()
        val arg = parts.getOrNull(1)

        if (cmd == "HELLO") {
            if (arg == null) { s.send("ERR usage: HELLO <name>"); return true }
            s.name = arg
            println("Client $arg connected from ${s.socket.remoteSocketAddress}")
            s.send("OK Hello, $arg! Type HELP for the list of commands")
            return true
        }
        if (s.name == "?" && cmd != "QUIT") {
            s.send("ERR introduce yourself first: HELLO <name>")
            return true
        }

        synchronized(lock) {
            when (cmd) {
                "CREATE" -> {
                    val seconds = parts.getOrNull(2)?.toLongOrNull()
                    when {
                        arg == null || seconds == null || seconds <= 0 ->
                            s.send("ERR usage: CREATE <name> <seconds>")
                        timers.containsKey(arg) -> s.send("ERR timer '$arg' already exists")
                        else -> {
                            val t = SharedTimer(arg, seconds * 1000, s.name)
                            t.participants.add(s)
                            timers[arg] = t
                            s.send("OK timer '$arg' created for ${fmt(t.durationMs)}, use START $arg")
                        }
                    }
                }
                "JOIN" -> withTimer(s, arg) { t ->
                    if (t.participants.add(s)) {
                        broadcast(t, "JOINED ${s.name} (participants: ${t.participants.size})")
                    }
                    s.send("OK joined '${t.name}': ${t.state}, ${fmt(t.remainingNow())} left")
                }
                "LEAVE" -> withTimer(s, arg) { t ->
                    if (t.participants.remove(s)) broadcast(t, "LEFT ${s.name}")
                    s.send("OK left '${t.name}'")
                }
                "START", "RESUME" -> withMember(s, arg) { t ->
                    val allowed = if (cmd == "START") TimerState.READY else TimerState.PAUSED
                    if (t.state != allowed) {
                        s.send("ERR cannot $cmd: timer is ${t.state}")
                    } else {
                        t.state = TimerState.RUNNING
                        t.startedAtNanos = System.nanoTime()
                        t.lastAnnouncedSec = (t.remainingMs + 999) / 1000
                        s.send("OK")
                        broadcast(t, "${if (cmd == "START") "STARTED" else "RESUMED"} by ${s.name}, ${fmt(t.remainingMs)} left")
                    }
                }
                "PAUSE" -> withMember(s, arg) { t ->
                    if (t.state != TimerState.RUNNING) {
                        s.send("ERR cannot PAUSE: timer is ${t.state}")
                    } else {
                        t.remainingMs = t.remainingNow()
                        t.state = TimerState.PAUSED
                        s.send("OK")
                        broadcast(t, "PAUSED by ${s.name}, ${fmt(t.remainingMs)} left")
                    }
                }
                "RESET" -> withMember(s, arg) { t ->
                    t.state = TimerState.READY
                    t.remainingMs = t.durationMs
                    s.send("OK")
                    broadcast(t, "RESET by ${s.name} to ${fmt(t.durationMs)}")
                }
                "STATUS" -> withTimer(s, arg) { t ->
                    s.send("OK ${t.name}: ${t.state}, ${fmt(t.remainingNow())} of ${fmt(t.durationMs)} left, " +
                           "participants: ${t.participants.joinToString { it.name }.ifEmpty { "none" }}")
                }
                "LIST" -> {
                    if (timers.isEmpty()) s.send("OK no timers yet")
                    else {
                        s.send("OK ${timers.size} timer(s):")
                        for (t in timers.values) {
                            s.send("  ${t.name}  ${t.state}  ${fmt(t.remainingNow())}  participants: ${t.participants.size}")
                        }
                    }
                }
                "HELP" -> s.send("OK commands: CREATE <name> <sec>, JOIN <name>, LEAVE <name>, START <name>, " +
                                 "PAUSE <name>, RESUME <name>, RESET <name>, STATUS <name>, LIST, QUIT")
                "QUIT" -> { s.send("OK bye"); return false }
                else -> s.send("ERR unknown command '$cmd', type HELP")
            }
        }
        return true
    }

    private inline fun withTimer(s: Session, name: String?, action: (SharedTimer) -> Unit) {
        val t = name?.let { timers[it] }
        if (t == null) s.send("ERR no such timer '${name ?: ""}' (see LIST)") else action(t)
    }

    /** Управлять таймером может только его участник. */
    private inline fun withMember(s: Session, name: String?, action: (SharedTimer) -> Unit) =
        withTimer(s, name) { t ->
            if (s in t.participants) action(t) else s.send("ERR join the timer first: JOIN ${t.name}")
        }
}

// ---------------------------------------------------------------------------
// Клиент
// ---------------------------------------------------------------------------

fun runClient(host: String, port: Int, name: String) {
    val socket = try { Socket(host, port) } catch (e: Exception) {
        println("Cannot connect to $host:$port - ${e.message}"); return
    }
    val out = PrintWriter(socket.getOutputStream(), true)
    val input = BufferedReader(InputStreamReader(socket.getInputStream()))

    // Отдельный поток печатает всё, что присылает сервер, - события приходят
    // в любой момент, даже пока пользователь набирает команду.
    val reader = thread(isDaemon = true) {
        try {
            while (true) {
                val line = input.readLine() ?: break
                println("<< $line")
            }
        } catch (_: Exception) { }
        println("Connection closed by the server")
        System.exit(0)
    }

    out.println("HELLO $name")
    println("Connected as $name. Type commands (HELP for the list, QUIT to exit).")
    while (true) {
        val line = readLine() ?: break
        if (line.isBlank()) continue
        out.println(line.trim())
        if (line.trim().equals("QUIT", ignoreCase = true)) break
    }
    reader.join(1000)
    socket.close()
}

fun main(args: Array<String>) {
    when (args.getOrNull(0)) {
        "server" -> TimerServer(args.getOrNull(1)?.toIntOrNull() ?: 9000,
                                args.getOrNull(2)?.toIntOrNull() ?: 5).run()
        "client" -> runClient(args.getOrNull(1) ?: "127.0.0.1",
                              args.getOrNull(2)?.toIntOrNull() ?: 9000,
                              args.getOrNull(3) ?: "user${(100..999).random()}")
        else -> {
            println("Usage:")
            println("  java -jar timers.jar server <port> [tick seconds]")
            println("  java -jar timers.jar client <host> <port> <name>")
        }
    }
}
