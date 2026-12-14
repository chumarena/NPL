;; 2.2 Восстановление бинарного дерева по результатам обходов (Scheme, рекурсия).
;;
;; Даны два обхода дерева с попарно различными ключами:
;;   симметричный (inorder)  + прямой (preorder)  или
;;   симметричный (inorder)  + обратный (postorder).
;; Нужно восстановить дерево.
;;
;; Идея (preorder + inorder): первый элемент preorder - корень. Его позиция
;; в inorder делит последовательность на левое и правое поддеревья; размер
;; левой части говорит, сколько элементов preorder относится к левому
;; поддереву. Для каждого поддерева рекурсивно решается та же задача.
;; Для postorder корень - последний элемент.
;;
;; Дерево - список (key left right), пустое дерево - '().
;;
;; Запуск (Chez Scheme):
;;   scheme --script tree.ss cases.txt
;; Формат файла: блоки из двух строк, разделённые пустой строкой:
;;   pre:  F B A D C E G I H        (или post: ...)
;;   in:   A B C D E F G H I
;; Строки, начинающиеся с #, - комментарии.

;; ---------------------------------------------------------------------------
;; Вспомогательные функции для списков и строк
;; ---------------------------------------------------------------------------

(define (fail . parts)
  ;; Ошибка с понятным сообщением: поднимаем строку, её ловит guard.
  (raise (apply string-append parts)))

(define (index-of x lst)
  ;; Позиция x в списке строк или #f.
  (let loop ((l lst) (i 0))
    (cond ((null? l) #f)
          ((string=? (car l) x) i)
          (else (loop (cdr l) (+ i 1))))))

(define (take lst n)
  (if (= n 0) '() (cons (car lst) (take (cdr lst) (- n 1)))))

(define (drop lst n)
  (if (= n 0) lst (drop (cdr lst) (- n 1))))

(define (last lst)
  (if (null? (cdr lst)) (car lst) (last (cdr lst))))

(define (but-last lst)
  (if (null? (cdr lst)) '() (cons (car lst) (but-last (cdr lst)))))

(define (has-duplicates? lst)
  (and (pair? lst)
       (or (index-of (car lst) (cdr lst))
           (has-duplicates? (cdr lst)))))

(define (same-set? a b)
  (and (= (length a) (length b))
       (let loop ((l a))
         (or (null? l) (and (index-of (car l) b) (loop (cdr l)))))))

(define (split-words s)
  ;; Делит строку на слова по пробелам и табуляциям.
  (let loop ((chars (string->list s)) (word '()) (words '()))
    (define (flush) (if (null? word) words (cons (list->string (reverse word)) words)))
    (cond ((null? chars) (reverse (flush)))
          ((memv (car chars) '(#\space #\tab #\return))
           (loop (cdr chars) '() (flush)))
          (else (loop (cdr chars) (cons (car chars) word) words)))))

(define (join strs)
  (if (null? strs) ""
      (fold-left (lambda (acc s) (string-append acc " " s)) (car strs) (cdr strs))))

;; ---------------------------------------------------------------------------
;; Дерево
;; ---------------------------------------------------------------------------

(define (make-node key left right) (list key left right))
(define (node-key t) (car t))
(define (node-left t) (cadr t))
(define (node-right t) (caddr t))

;; Восстановление по preorder + inorder (рекурсия).
(define (build-from-pre pre in)
  (if (null? in)
      '()
      (let* ((root (car pre))
             (pos (or (index-of root in)
                      (fail "traversals contradict each other: root " root
                            " is not in the inorder segment (" (join in) ")")))
             (left-in (take in pos))
             (right-in (drop in (+ pos 1)))
             (left-pre (take (cdr pre) pos))
             (right-pre (drop (cdr pre) pos)))
        (make-node root
                   (build-from-pre left-pre left-in)
                   (build-from-pre right-pre right-in)))))

;; Восстановление по postorder + inorder (рекурсия): корень - последний элемент.
(define (build-from-post post in)
  (if (null? in)
      '()
      (let* ((root (last post))
             (pos (or (index-of root in)
                      (fail "traversals contradict each other: root " root
                            " is not in the inorder segment (" (join in) ")")))
             (rest (but-last post))
             (left-in (take in pos))
             (right-in (drop in (+ pos 1))))
        (make-node root
                   (build-from-post (take rest pos) left-in)
                   (build-from-post (drop rest pos) right-in)))))

;; Обходы - тоже рекурсивные.
(define (preorder t)
  (if (null? t) '()
      (append (list (node-key t)) (preorder (node-left t)) (preorder (node-right t)))))

(define (inorder t)
  (if (null? t) '()
      (append (inorder (node-left t)) (list (node-key t)) (inorder (node-right t)))))

(define (postorder t)
  (if (null? t) '()
      (append (postorder (node-left t)) (postorder (node-right t)) (list (node-key t)))))

(define (level-order t)
  ;; Обход в ширину с очередью (очередь - список).
  (let loop ((queue (if (null? t) '() (list t))) (acc '()))
    (if (null? queue)
        (reverse acc)
        (let* ((n (car queue))
               (children (filter pair? (list (node-left n) (node-right n)))))
          (loop (append (cdr queue) children) (cons (node-key n) acc))))))

(define (height t)
  (if (null? t) 0 (+ 1 (max (height (node-left t)) (height (node-right t))))))

(define (leaves t)
  (cond ((null? t) 0)
        ((and (null? (node-left t)) (null? (node-right t))) 1)
        (else (+ (leaves (node-left t)) (leaves (node-right t))))))

(define (tree->sexp t)
  ;; Ключи-строки превращаем в числа или символы, чтобы печать была без кавычек.
  (define (key->datum k) (or (string->number k) (string->symbol k)))
  (if (null? t) '()
      (list (key->datum (node-key t)) (tree->sexp (node-left t)) (tree->sexp (node-right t)))))

(define (draw t depth)
  ;; Дерево "на боку": правое поддерево сверху, левое снизу, корень слева.
  (unless (null? t)
    (draw (node-right t) (+ depth 1))
    (display (make-string (* 4 depth) #\space))
    (display (node-key t))
    (newline)
    (draw (node-left t) (+ depth 1))))

;; ---------------------------------------------------------------------------
;; Обработка одного случая
;; ---------------------------------------------------------------------------

(define (validate kind first in)
  (cond ((not (= (length first) (length in)))
         (fail kind " has " (number->string (length first)) " keys, inorder has "
               (number->string (length in))))
        ((has-duplicates? in) (fail "inorder contains repeated keys"))
        ((has-duplicates? first) (fail kind " contains repeated keys"))
        ((not (same-set? first in)) (fail "the traversals contain different sets of keys"))))

(define (solve kind first in)
  (validate kind first in)
  (let ((tree (if (string=? kind "pre")
                  (build-from-pre first in)
                  (build-from-post first in))))
    ;; Финальная проверка: обходы восстановленного дерева должны совпасть с исходными.
    (unless (and (equal? (inorder tree) in)
                 (equal? (if (string=? kind "pre") (preorder tree) (postorder tree)) first))
      (fail "traversals contradict each other: no tree has both of them"))
    tree))

(define (report tree)
  (display "Tree (s-expression): ") (write (tree->sexp tree)) (newline)
  (display "Tree drawn sideways (root on the left, right subtree above):") (newline)
  (draw tree 1)
  (display "Height: ") (display (height tree))
  (display ", leaves: ") (display (leaves tree)) (newline)
  (display "Check - preorder:    ") (display (join (preorder tree))) (newline)
  (display "Check - inorder:     ") (display (join (inorder tree))) (newline)
  (display "Check - postorder:   ") (display (join (postorder tree))) (newline)
  (display "Breadth-first order: ") (display (join (level-order tree))) (newline))

(define (run-case number lines)
  ;; lines - список пар (метка . ключи) из одного блока файла.
  (display "=== Case ") (display number) (display " ===") (newline)
  (guard (e ((string? e) (display "Error: ") (display e) (newline)))
    (unless (= (length lines) 2)
      (fail "a case must contain exactly two lines (pre/post and in)"))
    (let* ((in-line (assoc "in" lines))
           (other (find (lambda (l) (member (car l) '("pre" "post"))) lines)))
      (unless (and in-line other)
        (fail "a case needs an 'in:' line and a 'pre:' or 'post:' line"))
      (display (car other)) (display ": ") (display (join (cdr other))) (newline)
      (display "in: ") (display (join (cdr in-line))) (newline)
      (report (solve (car other) (cdr other) (cdr in-line)))))
  (newline))

;; ---------------------------------------------------------------------------
;; Чтение файла
;; ---------------------------------------------------------------------------

(define (parse-line line)
  ;; "pre: A B C" -> ("pre" "A" "B" "C")
  (let ((words (split-words line)))
    (if (null? words) #f
        (let* ((label (car words))
               (n (string-length label)))
          (if (and (> n 1) (char=? (string-ref label (- n 1)) #\:))
              (cons (substring label 0 (- n 1)) (cdr words))
              (fail "line must start with 'pre:', 'post:' or 'in:' - got: " line))))))

(define (read-cases port)
  ;; Возвращает список блоков; блок - список разобранных строк.
  (let loop ((cases '()) (current '()))
    (let ((line (get-line port)))
      (cond ((eof-object? line)
             (reverse (if (null? current) cases (cons (reverse current) cases))))
            ((or (null? (split-words line))
                 (char=? (string-ref (car (split-words line)) 0) #\#))
             ;; пустая строка завершает блок, комментарий пропускаем
             (if (null? (split-words line))
                 (loop (if (null? current) cases (cons (reverse current) cases)) '())
                 (loop cases current)))
            (else (loop cases (cons line current)))))))

(define (main args)
  (if (null? args)
      (begin (display "Usage: scheme --script tree.ss <cases.txt>") (newline) (exit 1)))
  (let* ((file (car args))
         (port (guard (e (#t (display "Error: cannot open ") (display file) (newline) (exit 1)))
                 (open-input-file file)))
         (cases (read-cases port)))
    (close-port port)
    (let loop ((cs cases) (i 1))
      (unless (null? cs)
        (guard (e ((string? e)
                   (display "=== Case ") (display i) (display " ===") (newline)
                   (display "Error: ") (display e) (newline) (newline)))
          (run-case i (map parse-line (car cs))))
        (loop (cdr cs) (+ i 1))))))

(main (cdr (command-line)))
