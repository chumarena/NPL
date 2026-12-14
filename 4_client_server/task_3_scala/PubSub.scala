// 4.3 Сервер подписки на тематические каналы (Scala 3).
//
// Модель "издатель - подписчик" (publish/subscribe) поверх TCP.
// Каналы имеют иерархические имена через точку: news.sport, news.tech.ai.
// Шаблоны подписки:  *  - ровно один уровень (news.* -> news.sport),
//                    #  - любое число уровней, в том числе ноль (news.# -> news, news.tech.ai).
//
// Команды (по одной в строке):
//   NAME <имя>                    представиться (по умолчанию guestN)
//   SUBSCRIBE <канал|шаблон>      подписаться
//   UNSUBSCRIBE <канал|шаблон>    отписаться
//   PUBLISH <канал> <сообщение>   опубликовать
//   TOPICS                        активные каналы и число подписчиков
//   HISTORY <канал> <n>           последние n сообщений канала
//   QUIT
// Доставка: "MSG <канал> <время> <отправитель> <текст>". Клиент получает
// сообщение ровно один раз, даже если под канал подходят несколько его подписок.
//
// Запуск:
//   scala-cli run PubSub.scala --server=false --jvm system -- server 9200
//   scala-cli run PubSub.scala --server=false --jvm system -- client 127.0.0.1 9200 alice

import java.io.{BufferedReader, InputStreamReader, PrintWriter}
import java.net.{ServerSocket, Socket}
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import java.util.concurrent.{ArrayBlockingQueue, TimeUnit}
import java.util.concurrent.atomic.{AtomicBoolean, AtomicInteger}
import scala.collection.concurrent.TrieMap

// ---------------------------------------------------------------------------
// Сопоставление канала с шаблоном (рекурсия по уровням имени)
// ---------------------------------------------------------------------------

object Topics {
  def valid(name: String): Boolean =
    name.nonEmpty && name.split("\\.", -1).forall { level =>
      level == "*" || level == "#" ||
        (level.nonEmpty && level.forall(c => c.isLetterOrDigit || c == '_' || c == '-'))
    }

  def isPattern(name: String): Boolean = name.contains('*') || name.contains('#')

  def matches(pattern: String, topic: String): Boolean =
    matchLevels(pattern.split('.').toList, topic.split('.').toList)

  private def matchLevels(p: List[String], t: List[String]): Boolean = (p, t) match {
    case (Nil, Nil)             => true
    case ("#" :: pRest, _)      =>
      // "#" поглощает 0, 1, 2, ... уровней - пробуем все варианты.
      matchLevels(pRest, t) || (t.nonEmpty && matchLevels(p, t.tail))
    case ("*" :: pRest, _ :: tRest) => matchLevels(pRest, tRest)
    case (x :: pRest, y :: tRest)   => x == y && matchLevels(pRest, tRest)
    case _                      => false
  }
}

// ---------------------------------------------------------------------------
// Сервер
// ---------------------------------------------------------------------------

/** Кольцевой буфер последних сообщений канала. */
class History(capacity: Int) {
  private val buf = new Array[String](capacity)
  private var start = 0
  private var size = 0
  def add(msg: String): Unit = synchronized {
    buf((start + size) % capacity) = msg
    if (size < capacity) size += 1 else start = (start + 1) % capacity
  }
  def last(n: Int): Seq[String] = synchronized {
    val k = math.min(n, size)
    (size - k until size).map(i => buf((start + i) % capacity))
  }
}

class Client(val id: Int, socket: Socket, queueCapacity: Int) {
  @volatile var name: String = s"guest$id"
  val subscriptions: TrieMap[String, Unit] = TrieMap.empty     // потокобезопасное множество шаблонов
  // Исходящая очередь: медленный клиент не задерживает остальных.
  private val outbox = new ArrayBlockingQueue[String](queueCapacity)
  private val out = new PrintWriter(socket.getOutputStream, true, java.nio.charset.StandardCharsets.UTF_8)
  val alive = new AtomicBoolean(true)

  /** Поток-писатель: берёт строки из очереди и отправляет в сокет. */
  val writer: Thread = new Thread(() => {
    try {
      while (alive.get() || !outbox.isEmpty) {
        val line = outbox.poll(200, TimeUnit.MILLISECONDS)
        if (line != null) out.println(line)
      }
    } catch { case _: Exception => () }
  })
  writer.setDaemon(true)
  writer.start()

  /** false - очередь переполнена (клиент не успевает читать). */
  def send(line: String): Boolean = {
    if (!alive.get()) return false
    if (outbox.offer(line)) return true
    if (alive.getAndSet(false)) {
      println(s"Client #$id is too slow (queue full), disconnecting")
      try socket.close() catch { case _: Exception => () }
    }
    false
  }

  def close(drain: Boolean): Unit = {
    alive.set(false)
    if (drain) writer.join(1000)
    try socket.close() catch { case _: Exception => () }
  }
}

class PubSubServer(port: Int, historySize: Int = 20, queueCapacity: Int = 100) {
  private val clients = TrieMap.empty[Int, Client]
  private val histories = TrieMap.empty[String, History]   // каналы, в которые что-то публиковали
  private val ids = new AtomicInteger(0)
  private val timeFmt = DateTimeFormatter.ofPattern("HH:mm:ss")

  def run(): Unit = {
    val server = new ServerSocket(port)
    println(s"Pub/sub server listening on port $port")
    while (true) {
      val socket = server.accept()
      val client = new Client(ids.incrementAndGet(), socket, queueCapacity)
      clients.put(client.id, client)
      val t = new Thread(() => serve(client, socket))
      t.setDaemon(true)
      t.start()
    }
  }

  private def serve(c: Client, socket: Socket): Unit = {
    println(s"Client #${c.id} connected from ${socket.getRemoteSocketAddress}")
    c.send(s"OK welcome, you are ${c.name}. Commands: NAME, SUBSCRIBE, UNSUBSCRIBE, PUBLISH, TOPICS, HISTORY, QUIT")
    try {
      val in = new BufferedReader(new InputStreamReader(socket.getInputStream, java.nio.charset.StandardCharsets.UTF_8))
      var running = true
      while (running && c.alive.get()) {
        val line = in.readLine()
        if (line == null) running = false
        else if (line.trim.nonEmpty) running = handle(c, line.trim)
      }
    } catch { case _: Exception => () }
    finally disconnect(c)
  }

  private def disconnect(c: Client, drain: Boolean = true): Unit = {
    if (clients.remove(c.id).isDefined) {
      c.subscriptions.clear()       // все подписки клиента удаляются
      c.close(drain)
      println(s"Client #${c.id} (${c.name}) disconnected")
    }
  }

  /** Обработка одной команды; false - клиент вышел. */
  private def handle(c: Client, line: String): Boolean = {
    val parts = line.split("\\s+", 3)
    parts(0).toUpperCase match {
      case "NAME" if parts.length >= 2 =>
        c.name = parts(1); c.send(s"OK you are ${c.name}")
      case "SUBSCRIBE" if parts.length >= 2 =>
        val p = parts(1)
        if (!Topics.valid(p)) c.send(s"ERR bad channel or pattern '$p'")
        else { c.subscriptions.put(p, ()); c.send(s"OK subscribed to $p") }
      case "UNSUBSCRIBE" if parts.length >= 2 =>
        if (c.subscriptions.remove(parts(1)).isDefined) c.send(s"OK unsubscribed from ${parts(1)}")
        else c.send(s"ERR you are not subscribed to ${parts(1)}")
      case "PUBLISH" if parts.length == 3 =>
        val topic = parts(1)
        if (!Topics.valid(topic) || Topics.isPattern(topic)) c.send(s"ERR bad channel name '$topic' (no * or # allowed)")
        else c.send(s"OK delivered to ${publish(c, topic, parts(2))} subscriber(s)")
      case "TOPICS" =>
        val topics = (histories.keySet ++ clients.values.flatMap(_.subscriptions.keys).filterNot(Topics.isPattern)).toSeq.sorted
        if (topics.isEmpty) c.send("OK no active channels")
        else {
          c.send(s"OK ${topics.size} channel(s):")
          topics.foreach(t => c.send(s"  $t  subscribers: ${subscribersOf(t).size}"))
        }
      case "HISTORY" if parts.length == 3 && parts(2).toIntOption.exists(_ > 0) =>
        val msgs = histories.get(parts(1)).map(_.last(parts(2).toInt)).getOrElse(Seq.empty)
        c.send(s"OK ${msgs.size} message(s) in ${parts(1)}")
        msgs.foreach(m => c.send("  " + m))
      case "QUIT" =>
        c.send("OK bye"); return false
      case _ =>
        c.send(s"ERR unknown command or wrong arguments: $line")
    }
    true
  }

  private def subscribersOf(topic: String): Iterable[Client] =
    clients.values.filter(_.subscriptions.keys.exists(p => Topics.matches(p, topic)))

  private def publish(from: Client, topic: String, text: String): Int = {
    val msg = s"MSG $topic ${LocalTime.now.format(timeFmt)} ${from.name} $text"
    histories.getOrElseUpdate(topic, new History(historySize)).add(msg.stripPrefix("MSG "))
    // Каждый подписчик - один раз, сколько бы его шаблонов ни совпало.
    val targets = subscribersOf(topic).toList
    var delivered = 0
    for (c <- targets) {
      if (!c.send(msg)) {
        disconnect(c, drain = false)
      } else delivered += 1
    }
    delivered
  }
}

// ---------------------------------------------------------------------------
// Клиент
// ---------------------------------------------------------------------------

def runClient(host: String, port: Int, name: String): Unit = {
  val socket = try new Socket(host, port) catch {
    case e: Exception => println(s"Cannot connect to $host:$port - ${e.getMessage}"); return
  }
  val out = new PrintWriter(socket.getOutputStream, true, java.nio.charset.StandardCharsets.UTF_8)
  val in = new BufferedReader(new InputStreamReader(socket.getInputStream, java.nio.charset.StandardCharsets.UTF_8))
  // Входящие сообщения печатаются отдельным потоком - асинхронно с вводом.
  val reader = new Thread(() => {
    try {
      var line = in.readLine()
      while (line != null) { println(s"<< $line"); line = in.readLine() }
    } catch { case _: Exception => () }
    println("Connection closed")
    System.exit(0)   // Java-метод возвращает Unit (sys.exit вернул бы Nothing - в лямбде Runnable это ошибка)
  })
  reader.setDaemon(true)
  reader.start()
  out.println(s"NAME $name")
  var line = scala.io.StdIn.readLine()
  while (line != null) {
    if (line.trim.nonEmpty) out.println(line.trim)
    if (line.trim.equalsIgnoreCase("QUIT")) { reader.join(1000); socket.close(); return }
    line = scala.io.StdIn.readLine()
  }
  reader.join(1000)
  socket.close()
}

@main def pubsub(args: String*): Unit = args.toList match {
  case "server" :: rest => new PubSubServer(rest.headOption.flatMap(_.toIntOption).getOrElse(9200)).run()
  case "client" :: host :: port :: rest => runClient(host, port.toInt, rest.headOption.getOrElse("user"))
  case "test" :: Nil =>
    // Быстрая самопроверка сопоставления шаблонов.
    val cases = List(("news.*", "news.sport", true), ("news.*", "news.tech.ai", false), ("news.#", "news", true),
      ("news.#", "news.tech.ai", true), ("#", "a.b.c", true), ("*.ai", "tech.ai", true), ("news.sport", "news.sport", true),
      ("news.#.ai", "news.tech.ml.ai", true), ("news.*", "news", false), ("a.b", "a.c", false))
    for ((p, t, expected) <- cases)
      println(f"$p%-12s $t%-16s ${Topics.matches(p, t)}%-6s ${if (Topics.matches(p, t) == expected) "OK" else "FAIL"}")
    require(cases.forall { case (p, t, expected) => Topics.matches(p, t) == expected })
    require(Topics.valid("news.#") && !Topics.valid("news.a*") && !Topics.valid("a..b"))
  case _ =>
    println("Usage:\n  scala-cli run PubSub.scala --server=false --jvm system -- server [port]\n  scala-cli run PubSub.scala --server=false --jvm system -- client <host> <port> <name>\n  scala-cli run PubSub.scala --server=false --jvm system -- test")
}
