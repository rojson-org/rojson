<?php

declare(strict_types=1);

use Rojson\BigInt;
use Rojson\Bytes;
use Rojson\Decoder;
use Rojson\Encoder;
use Rojson\RojsonException;

extension_loaded('rojson') || exit("load the rojson extension\n");
spl_autoload_register(static function (string $class): void {
    require __DIR__ . '/../../php/src/' . substr($class, 7) . '.php';
});
ini_set('memory_limit', '1G');
error_reporting(E_ALL);
mt_srand($seed = (int) ($argv[1] ?? 1));
$documents = (int) ($argv[2] ?? 3000);

const NAMES = ['id', 'name', 'total', '5', '-3', '007', '', 'größe', 'x y', "a\tb", 'created', '9223372036854775807', '9223372036854775808'];

function random_value(int $depth): mixed
{
    return match (mt_rand(0, $depth > 4 ? 13 : 19)) {
        0 => null,
        1 => (bool) mt_rand(0, 1),
        2, 3 => mt_rand(-5, 300),
        4 => [PHP_INT_MIN, PHP_INT_MAX, mt_rand() << 31, 0][mt_rand(0, 3)],
        5 => mt_rand(-9999, 9999) / 100,
        6 => [NAN, INF, -INF, -0.0, 1e300, 0.1 + 0.2][mt_rand(0, 5)],
        7 => str_repeat('日本 ', mt_rand(0, 40)),
        8 => ['', 'a', "with\0null", 'Zürich', '12'][mt_rand(0, 4)],
        9 => gmdate(['Y-m-d', 'Y-m-d\TH:i:s\Z', 'Y-m-d H:i:s'][mt_rand(0, 2)], mt_rand()),
        10 => sprintf('%08x-0000-4000-8000-%012x', mt_rand(), mt_rand()),
        11 => new Bytes(substr(random_bytes(20), mt_rand(0, 20))),
        12 => new BigInt('-' . str_repeat('9', mt_rand(20, 60))),
        13 => 'customer ' . mt_rand(0, 5),
        14, 15 => random_object($depth),
        default => random_list($depth),
    };
}

function random_object(int $depth): array|stdClass
{
    $o = [];
    for ($n = mt_rand(0, 9) ? mt_rand(1, 6) : mt_rand(20, 90); $n; $n--) {
        $o[mt_rand(0, 3) ? NAMES[array_rand(NAMES)] : 'k' . mt_rand(0, 99)] = random_value($depth + 1);
    }
    return mt_rand(0, 1) && !array_is_list($o) ? $o : (object) $o;
}

function random_table(int $rows): array
{
    $has_gaps = mt_rand(0, 1);
    $fields = [];
    foreach (array_rand(NAMES, 4) as $k) {
        $fields[NAMES[$k]] = mt_rand(0, 5);
    }
    $table = [];
    for ($i = 0; $i < $rows; $i++) {
        $o = new stdClass();
        foreach ($fields as $name => $type) {
            if ($has_gaps && !mt_rand(0, 3)) {
                continue;
            }
            $o->{$name} = match ($type) {
                0 => $i,
                1 => $i / 4,
                2 => 'text ' . $i % 5,
                3 => mt_rand(0, 3) ? $i : null,
                4 => ['x' => $i, 'y' => [$i]],
                5 => random_value(5),
            };
        }
        $table[] = $o;
    }
    return $table;
}

function random_list(int $depth): array
{
    $n = mt_rand(0, 6) ? mt_rand(0, 12) : mt_rand(30, 200);
    $values = [];
    switch (mt_rand(0, 3)) {
        case 0:
            return random_table($n);
        case 1:
            $first = random_value(5);
            for ($i = 0; $i < $n; $i++) {
                $values[] = is_int($first) ? mt_rand(-9, 9) + $i : (is_string($first) ? "$first$i" : $first);
            }
            return $values;
        default:
            for ($i = 0; $i < min($n, 12); $i++) {
                $values[] = random_value($depth + 1);
            }
            return $values;
    }
}

function exact_form(mixed $x): string
{
    if (is_float($x)) {
        return 'f' . (is_nan($x) ? 'NaN' : bin2hex(pack('E', $x)));
    }
    if (!is_array($x) && !$x instanceof stdClass) {
        return serialize($x);
    }
    $s = is_array($x) ? '[' : '{';
    foreach ((array) $x as $k => $y) {
        $s .= (is_array($x) ? serialize($k) : serialize((string) $k)) . exact_form($y);
    }
    return "$s]";
}

function unordered_form(mixed $x): string
{
    if (!is_array($x) && !$x instanceof stdClass) {
        return exact_form($x);
    }
    if (is_array($x) && array_is_list($x)) {
        return '[' . implode(',', array_map('unordered_form', $x)) . ']';
    }
    $fields = [];
    foreach ($x as $k => $y) {
        $fields[] = serialize((string) $k) . unordered_form($y);
    }
    sort($fields);
    return '{' . implode(',', $fields) . '}';
}

function attempt(callable $f): array
{
    try {
        return [exact_form($f()), null];
    } catch (RojsonException $e) {
        return [null, $e->getMessage()];
    }
}

function check(bool $ok, string $name, string $b): void
{
    global $seed;
    if (!$ok) {
        file_put_contents("failed-$seed.rojson", $b);
        echo "failed: $name (seed $seed). The data is in failed-$seed.rojson\n";
        exit(1);
    }
}

$rejected = 0;
$max_values = 50_000_000;
$max_bytes = 1 << 28;
for ($d = 0; $d < $documents; $d++) {
    $value = mt_rand(0, 2) ? random_object(0) : random_value(0);
    foreach ([true, false] as $compress) {
        $b = rojson_encode($value, $compress);
        $pure = Encoder::encode($value, $compress);
        foreach ([$b, $pure] as $x) {
            $fields = [null, null, ['id', '5'], []][mt_rand(0, 3)];
            foreach ([true, false] as $associative) {
                $native = attempt(static fn () => rojson_decode($x, $associative, $fields, $max_values, $max_bytes));
                $expected = attempt(static fn () => Decoder::decode($x, $associative, $fields, $max_values, $max_bytes));
                check($native === $expected, 'decoding', $x);
                check($native[1] === null, "rejected its own data: $native[1]", $x);
            }
        }
        check(unordered_form(rojson_decode($b)) === unordered_form($value), 'encoding', $b);
        check(unordered_form(rojson_decode($pure)) === unordered_form($value), 'encoding in PHP', $pure);
        for ($k = 0; $k < 4; $k++) {
            $x = substr($b, 0, -4);
            for ($q = mt_rand(1, 3); $q; $q--) {
                $x[mt_rand(3, strlen($x) - 1)] = chr(mt_rand(0, 3) ? mt_rand(0, 255) : mt_rand(0, 16));
            }
            if (!mt_rand(0, 4)) {
                $x = substr($x, 0, mt_rand(4, strlen($x)));
            }
            $x .= pack('V', crc32($x));
            $associative = (bool) mt_rand(0, 1);
            $native = attempt(static fn () => rojson_decode($x, $associative, null, 200_000, 1 << 24));
            $expected = attempt(static fn () => Decoder::decode($x, $associative, null, 200_000, 1 << 24));
            check($native[0] === $expected[0], "corrupted data: $native[1] / $expected[1]", $x);
            $rejected += $native[1] !== null;
        }
    }
}
echo "OK: $documents documents, ", 8 * $documents, " corrupted ($rejected rejected)\n";
