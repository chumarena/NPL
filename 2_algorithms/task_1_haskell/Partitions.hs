-- 2.1 Генерация разбиений множества (Haskell, рекурсия).
--
-- Разбиение множества - набор непустых попарно непересекающихся подмножеств
-- (блоков), объединение которых даёт всё множество.
--
-- Рекурсия по первому элементу: разбиения множества {x} ∪ S получаются из
-- каждого разбиения S двумя способами:
--   1) x образует отдельный блок;
--   2) x добавляется в один из существующих блоков.
-- База рекурсии: у пустого множества ровно одно разбиение - пустое.
--
-- Списки в Haskell ленивые, поэтому можно взять первые k разбиений даже
-- для большого множества - остальные просто не будут вычислены.
--
-- Запуск:
--   ghc -O2 Partitions.hs -o partitions
--   ./partitions all 4            все разбиения {1..4}
--   ./partitions all 15 10        первые 10 разбиений {1..15}
--   ./partitions list a b c       разбиения заданного списка элементов
--   ./partitions count 12         число разбиений и сверка с числами Белла
--   ./partitions blocks 5 2       разбиения ровно на k блоков + числа Стирлинга

module Main (main) where

import Data.List (intercalate, sortOn, sort)
import qualified Data.Set as Set
import System.Environment (getArgs)
import System.Exit (exitFailure)
import Text.Read (readMaybe)

type Block = [Int]
type Partition = [Block]

-- | Все разбиения списка различных элементов (рекурсивное определение).
partitions :: [a] -> [[[a]]]
partitions [] = [[]]
partitions (x : xs) = concatMap (insertEverywhere x) (partitions xs)

-- | Все способы добавить элемент x в разбиение p:
--   отдельным блоком или в один из существующих блоков.
insertEverywhere :: a -> [[a]] -> [[[a]]]
insertEverywhere x p = ([x] : p) : [before ++ [x : b] ++ after | (before, b : after) <- splits p]
  where
    splits ys = [splitAt i ys | i <- [0 .. length ys - 1]]

-- | Канонический вид: элементы блока по возрастанию, блоки по первому элементу.
canonical :: Ord a => [[a]] -> [[a]]
canonical = sortOn head . map sort

showPartition :: Show a => [[a]] -> String
showPartition p = "{" ++ intercalate "," (map showBlock p) ++ "}"
  where
    showBlock b = "{" ++ intercalate "," (map show b) ++ "}"

showNamed :: [[String]] -> String
showNamed p = "{" ++ intercalate "," ["{" ++ intercalate "," b ++ "}" | b <- p] ++ "}"

-- | Числа Белла через треугольник Белла (треугольник Пирса):
--   каждая строка начинается с последнего элемента предыдущей,
--   следующий элемент = левый сосед + элемент над этим соседом.
bellNumbers :: [Integer]
bellNumbers = map head (iterate nextRow [1])
  where
    nextRow row = scanl (+) (last row) row

-- | Числа Стирлинга второго рода: S(n,k) = k*S(n-1,k) + S(n-1,k-1).
stirling2 :: Int -> Int -> Integer
stirling2 0 0 = 1
stirling2 _ 0 = 0
stirling2 0 _ = 0
stirling2 n k = fromIntegral k * stirling2 (n - 1) k + stirling2 (n - 1) (k - 1)

-- ---------------------------------------------------------------------------
-- Режимы работы
-- ---------------------------------------------------------------------------

modeAll :: Int -> Maybe Int -> IO ()
modeAll n limit = do
  let ps = map canonical (partitions [1 .. n])
      shown = maybe ps (`take` ps) limit
  mapM_ (\(i, p) -> putStrLn (show i ++ ". " ++ showPartition p)) (zip [1 :: Int ..] shown)
  case limit of
    Nothing -> putStrLn ("Total: " ++ show (length ps) ++ " (Bell number B(" ++ show n ++ ") = "
                         ++ show (bellNumbers !! n) ++ ")")
    Just _ -> putStrLn ("Shown first " ++ show (length shown) ++ " partitions (lazy generation, total would be "
                         ++ show (bellNumbers !! n) ++ ")")

modeList :: [String] -> IO ()
modeList items
  | Set.size (Set.fromList items) /= length items = failWith "elements must be distinct"
  | otherwise = do
      let ps = map canonical (partitions items)
      mapM_ (\(i, p) -> putStrLn (show i ++ ". " ++ showNamed p)) (zip [1 :: Int ..] ps)
      putStrLn ("Total: " ++ show (length ps))

modeCount :: Int -> IO ()
modeCount n = do
  putStrLn "  n   generated        Bell B(n)   duplicates   check"
  mapM_ row [1 .. n]
  where
    row i = do
      let ps = map canonical (partitions [1 .. i])
          cnt = toInteger (length ps)
          bell = bellNumbers !! i
          -- Проверка отсутствия дубликатов через Set (для больших n слишком дорого по памяти).
          dups = if i <= 9 then show (length ps - Set.size (Set.fromList ps)) else "-"
          ok = cnt == bell && (dups == "0" || dups == "-")
      putStrLn (pad 3 (show i) ++ pad 12 (show cnt) ++ pad 17 (show bell) ++ pad 13 dups
                ++ "   " ++ (if ok then "OK" else "FAIL"))
    pad w s = replicate (w - length s) ' ' ++ s

modeBlocks :: Int -> Int -> IO ()
modeBlocks n k = do
  let ps = filter ((== k) . length) (map canonical (partitions [1 .. n]))
  mapM_ (\(i, p) -> putStrLn (show i ++ ". " ++ showPartition p)) (zip [1 :: Int ..] ps)
  let s = stirling2 n k
  putStrLn ("Partitions of {1.." ++ show n ++ "} into " ++ show k ++ " blocks: " ++ show (length ps))
  putStrLn ("Stirling number S(" ++ show n ++ "," ++ show k ++ ") = " ++ show s
            ++ (if toInteger (length ps) == s then "  -> OK" else "  -> FAIL"))

failWith :: String -> IO a
failWith msg = putStrLn ("Error: " ++ msg) >> exitFailure

readNat :: String -> IO Int
readNat s = case readMaybe s of
  Just v | v >= 0 -> return v
  _ -> failWith ("expected a non-negative integer, got '" ++ s ++ "'")

usage :: IO a
usage = failWith "usage: partitions all <n> [limit] | list <x1> <x2> ... | count <n> | blocks <n> <k>"

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["all", n] -> readNat n >>= \v -> modeAll v Nothing
    ["all", n, l] -> do v <- readNat n; lim <- readNat l; modeAll v (Just lim)
    ("list" : items@(_ : _)) -> modeList items
    ["count", n] -> readNat n >>= modeCount
    ["blocks", n, k] -> do a <- readNat n; b <- readNat k; modeBlocks a b
    _ -> usage
