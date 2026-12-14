;; 1.3 Бронирование мест в кинозале через программную транзакционную память (Clojure).
;;
;; Зал из R x C мест, каждое место - отдельный ref: nil (свободно) или номер клиента.
;; M клиентов одновременно (каждый в своём future) бронируют группы из 1-4 соседних
;; мест в одном ряду. Проверка "все места свободны" и запись выполняются в одной
;; транзакции dosync: группа бронируется целиком или не бронируется совсем.
;; Если две транзакции претендуют на одно место, STM перезапускает одну из них.
;;
;; Запуск:
;;   java -cp "clojure-1.12.0.jar;spec.alpha-0.5.238.jar;core.specs.alpha-0.4.74.jar" clojure.main cinema.clj 8 12 20
;;   (на Linux/macOS разделитель в -cp - двоеточие, либо просто: clojure -M cinema.clj 8 12 20)
;; Аргументы: R C M [групп на клиента] [попыток на группу] [seed]

(ns cinema)

;; ---------------------------------------------------------------------------
;; Зал и счётчики
;; ---------------------------------------------------------------------------

(defn make-hall
  "Вектор рядов, каждый ряд - вектор ref'ов (по одному на место)."
  [rows cols]
  (vec (for [_ (range rows)]
         (vec (for [_ (range cols)] (ref nil))))))

;; Сколько раз выполнялось тело транзакции. При конфликте STM выполняет тело
;; повторно, поэтому (входы - число транзакций) = число перезапусков.
(def tx-body-runs (atom 0))
(def tx-count (atom 0))

;; ---------------------------------------------------------------------------
;; Бронирование
;; ---------------------------------------------------------------------------

(defn try-book!
  "Пытается одной транзакцией занять места [col, col+size) в ряду row.
   Возвращает true, если группа забронирована целиком."
  [hall client row col size]
  (swap! tx-count inc)
  (dosync
    (swap! tx-body-runs inc)
    (let [seats (map #(get-in hall [row %]) (range col (+ col size)))]
      (if (every? #(nil? @%) seats)
        (do
          ;; Небольшая пауза между проверкой и записью - чтобы конфликты
          ;; между потоками действительно случались и было что показать.
          (Thread/sleep 1)
          (doseq [s seats] (ref-set s client))
          true)
        false))))

(defn client-work
  "Клиент хочет забронировать `groups` групп. Для каждой группы он выбирает
   размер 1-4 и пробует случайные позиции, пока не получится или пока не
   кончатся попытки. Возвращает список результатов."
  [hall client groups max-tries seed]
  (let [rnd (java.util.Random. (+ seed client))
        rows (count hall)
        cols (count (first hall))]
    (doall
      (for [_ (range groups)]
        (let [size (inc (.nextInt rnd (min cols 4)))]
          (loop [attempt 1]
            (let [row (.nextInt rnd rows)
                  col (.nextInt rnd (inc (- cols size)))]
              (cond
                (try-book! hall client row col size)
                {:client client :ok true :row row :col col :size size}

                (< attempt max-tries) (recur (inc attempt))

                :else {:client client :ok false :size size}))))))))

;; ---------------------------------------------------------------------------
;; Вывод и проверки
;; ---------------------------------------------------------------------------

(defn print-hall [hall]
  (println "      " (apply str (map #(format "%3d" (inc %)) (range (count (first hall))))))
  (doseq [[r row] (map-indexed vector hall)]
    (println (format "row %2d" (inc r))
             (apply str (map #(if-let [c @%] (format "%3d" c) "  .") row)))))

(defn check-invariants
  "Возвращает список нарушений (пустой - всё в порядке)."
  [hall bookings]
  (let [ok (filter :ok bookings)
        cols (count (first hall))
        ;; Все места из успешных бронирований: [row col client]
        claimed (for [{:keys [row col size client]} ok
                      c (range col (+ col size))]
                  [row c client])
        seat-keys (map (fn [[r c _]] [r c]) claimed)
        occupied (for [r (range (count hall)) c (range cols)
                       :let [v @(get-in hall [r c])] :when v]
                   [r c v])]
    (cond-> []
      (not= (count seat-keys) (count (distinct seat-keys)))
      (conj "some seat belongs to two bookings")

      (some (fn [[r c client]] (not= client @(get-in hall [r c]))) claimed)
      (conj "hall content does not match bookings")

      (some (fn [{:keys [col size]}] (or (neg? col) (> (+ col size) cols))) ok)
      (conj "a group goes outside the row")

      (not= (count occupied) (reduce + (map :size ok)))
      (conj "number of occupied seats != sum of successful group sizes"))))

;; ---------------------------------------------------------------------------
;; main
;; ---------------------------------------------------------------------------

(defn parse-int [s default]
  (if s (Integer/parseInt s) default))

(defn -main [& args]
  (let [[r c m g t s] args
        rows (parse-int r 8)
        cols (parse-int c 12)
        clients (parse-int m 20)
        groups (parse-int g 2)
        tries (parse-int t 5)
        seed (parse-int s 42)
        _ (when-not (every? pos? [rows cols clients groups tries])
            (throw (IllegalArgumentException. "Rows, columns, clients, groups and tries must be positive")))
        hall (make-hall rows cols)
        start (System/nanoTime)
        ;; Каждый клиент работает в своём потоке (future).
        futures (doall (for [id (range 1 (inc clients))]
                         (future (client-work hall id groups tries seed))))
        bookings (doall (mapcat deref futures))
        ms (/ (- (System/nanoTime) start) 1e6)
        ok (filter :ok bookings)
        problems (check-invariants hall bookings)]
    (println (format "Hall %dx%d, clients: %d, groups per client: %d, tries per group: %d"
                     rows cols clients groups tries))
    (println)
    (print-hall hall)
    (println)
    (println "Successful bookings:  " (count ok)
             (str "(" (reduce + (map :size ok)) " seats)"))
    (println "Failed bookings:      " (- (count bookings) (count ok)))
    (println "Transactions:         " @tx-count)
    (println "Transaction restarts: " (- @tx-body-runs @tx-count))
    (println (format "Time: %.1f ms" ms))
    (println)
    (if (empty? problems)
      (println "Invariant check: OK (no seat sold twice, groups are contiguous)")
      (doseq [p problems] (println "Invariant violated:" p)))
    (when (seq problems) (throw (IllegalStateException. "Invariant check failed")))))

(try
  (apply -main *command-line-args*)
  (catch Exception e
    (binding [*out* *err*] (println "Error:" (.getMessage e)))
    (System/exit 1))
  (finally (shutdown-agents)))
