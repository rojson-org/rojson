<?php

declare(strict_types=1);

use Rojson\BigInt;
use Rojson\Bytes;
use Rojson\Rojson;
use Rojson\RojsonException;

spl_autoload_register(static function (string $class): void {
    if (str_starts_with($class, 'Rojson\\')) {
        require __DIR__ . '/../src/' . substr($class, 7) . '.php';
    }
});
require __DIR__ . '/../src/functions.php';
error_reporting(E_ALL);
set_error_handler(static function (int $level, string $message, string $file, int $line): bool {
    if (error_reporting() & $level) {
        throw new ErrorException($message, 0, $level, $file, $line);
    }
    return false;
});

function untag(mixed $x): mixed
{
    if (is_array($x)) {
        return array_map('untag', $x);
    }
    if (!$x instanceof stdClass) {
        return $x;
    }
    $a = (array) $x;
    if (count($a) === 1 && isset($a['$bytes'])) {
        return new Bytes(hex2bin($a['$bytes']));
    }
    if (count($a) === 1 && isset($a['$float'])) {
        return ['NaN' => NAN, 'inf' => INF, '-inf' => -INF][$a['$float']];
    }
    return (object) array_map('untag', $a);
}

function from_json(string $s): mixed
{
    $s = preg_replace_callback('/"(?:[^"\\\\]|\\\\.)*+"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/', static function (array $m): string {
        return !preg_match('/^-?\d{19,}\z/', $m[0]) || (string) (int) $m[0] === $m[0] ? $m[0] : '{"$int":"' . $m[0] . '"}';
    }, $s);
    $restore = static function (mixed $x) use (&$restore): mixed {
        if ($x instanceof stdClass) {
            $a = (array) $x;
            return count($a) === 1 && isset($a['$int']) ? new BigInt($a['$int']) : (object) array_map($restore, $a);
        }
        return is_array($x) ? array_map($restore, $x) : $x;
    };
    return $restore(untag(json_decode($s, false, 2000, JSON_THROW_ON_ERROR)));
}

function to_json(mixed $x): string
{
    return match (true) {
        $x instanceof Bytes => '{"$bytes":"' . bin2hex($x->data) . '"}',
        $x instanceof BigInt => $x->value,
        is_float($x) => is_nan($x) ? '{"$float":"NaN"}' : (is_infinite($x) ? '{"$float":"' . ($x < 0 ? '-' : '') . 'inf"}'
            : json_encode($x, JSON_PRESERVE_ZERO_FRACTION)),
        is_array($x) => '[' . implode(',', array_map('to_json', $x)) . ']',
        $x instanceof stdClass => '{' . implode(',', array_map(
            static fn (string|int $k, mixed $y): string => json_encode((string) $k) . ':' . to_json($y),
            array_keys((array) $x),
            array_values((array) $x),
        )) . '}',
        default => json_encode($x, JSON_THROW_ON_ERROR),
    };
}

function same(mixed $a, mixed $b): bool
{
    if ($a instanceof stdClass && $b instanceof stdClass) {
        [$a, $b] = [(array) $a, (array) $b];
        if (count($a) !== count($b)) {
            return false;
        }
        foreach ($a as $k => $x) {
            if (!array_key_exists($k, $b) || !same($x, $b[$k])) {
                return false;
            }
        }
        return true;
    }
    if (is_array($a) && is_array($b)) {
        return count($a) === count($b) && !in_array(false, array_map('same', $a, $b), true);
    }
    if (is_float($a) && is_float($b)) {
        return is_nan($a) ? is_nan($b) : pack('E', $a) === pack('E', $b);
    }
    return is_object($a) ? $a == $b && $a::class === get_debug_type($b) : $a === $b;
}

function check(bool $ok, string $name): void
{
    if (!$ok) {
        throw new Exception("failed: $name");
    }
}

function rejects(callable $f, string $name): void
{
    try {
        $f();
    } catch (RojsonException) {
        return;
    }
    throw new Exception("should have been rejected: $name");
}

if (isset($argv[1])) {
    if (!in_array($argv[1], ['read', 'write'], true)) {
        fwrite(STDERR, "usage: php run.php [read|write]\n");
        exit(2);
    }
    ini_set('memory_limit', '2G');
    foreach (explode("\n", stream_get_contents(STDIN)) as $line) {
        if ($argv[1] === 'write') {
            echo bin2hex(Rojson::encode(from_json($line))), "\n";
            continue;
        }
        try {
            echo to_json(Rojson::decode(hex2bin($line), false, null, 50_000_000, 1 << 30)), "\n";
        } catch (RojsonException) {
            echo "ERROR\n";
        }
    }
    exit;
}

enum Country: string
{
    case Canada = 'CA';
}

$kit = json_decode(file_get_contents(__DIR__ . '/../../../spec/conformance.json'));
foreach ($kit->valid as $case) {
    $expected = from_json($case->json);
    check(same(Rojson::decode(hex2bin($case->hex)), $expected), $case->name);
    foreach ([true, false] as $compress) {
        check(same(Rojson::decode(Rojson::encode($expected, $compress)), $expected), "$case->name, encoded again");
    }
}
foreach ($kit->invalid as $case) {
    rejects(static fn () => Rojson::decode(hex2bin($case->hex)), $case->name);
}

$table = [];
for ($i = 0; $i < 5000; $i++) {
    $table[] = ['id' => $i, 'text' => 'text ' . $i % 9, 'price' => $i / 4, 'stock' => $i % 7 ? $i : null]
        + ($i % 3 ? [] : ['only sometimes é' => [$i, 'x']]);
}
$b = rojson_encode($table);
check(rojson_decode($b, true) === $table, 'table');
check(rojson_decode($b, true, ['price']) === array_map(static fn (array $row): array => ['price' => $row['price']], $table), 'one field');
check(rojson_decode($b)[3]->text === 'text 3', 'stdClass');
rejects(static fn () => Rojson::decode($b, maxValues: 100), 'maxValues');

$b = Rojson::encode([["\0A\0role" => 1, 'role' => 2]]);
rejects(static fn () => Rojson::decode($b), 'property that PHP would hide');
check(Rojson::decode($b, true) === [["\0A\0role" => 1, 'role' => 2]], 'name with a null character, as array');
$stream = fopen('php://memory', 'w+');
fwrite($stream, "ROJS\xff\xff\xff\x3f");
rewind($stream);
rejects(static fn () => iterator_to_array(Rojson::readStream($stream)), 'block that announces more than it holds');
rejects(static fn () => Rojson::decode($b, maxBytes: 100), 'maxBytes');
for ($i = 0; $i < min(500, strlen($b)); $i++) {
    rejects(static fn () => Rojson::decode(substr($b, 0, $i)), 'truncated');
}

$customer = new class {
    public string $name = 'Kelly';
    public Country $country = Country::Canada;
    public ?string $nothing = null;
    private string $secret = 'must not be encoded';
    public DateTimeImmutable $created;
    public Bytes $photo;

    public function __construct()
    {
        $this->created = new DateTimeImmutable('2026-12-30T11:59:00.123-03:00');
        $this->photo = new Bytes("\xff\0\1");
    }
};
$decoded = rojson_decode(rojson_encode($customer), true);
check($decoded['created'] === '2026-12-30T11:59:00.123-03:00' && $decoded['country'] === 'CA' && !isset($decoded['secret'])
    && array_key_exists('nothing', $decoded) && $decoded['photo']->data === "\xff\0\1", 'PHP object');
check(rojson_decode(rojson_encode(new DateTime('2026-01-02 03:04:05 UTC'))) === '2026-01-02T03:04:05Z', 'DateTime');
check(rojson_decode(rojson_encode(new ArrayObject(['a' => 1])))->a === 1, 'ArrayObject');
if (function_exists('simplexml_load_string')) {
    $xml = simplexml_load_string('<l a="1"><t>a</t><t>b</t><v/><g><t>c</t></g></l>');
    check(rojson_decode(rojson_encode($xml), true) === json_decode(json_encode($xml), true), 'SimpleXML');
}
check(rojson_encode([]) === rojson_encode(new ArrayObject([])), 'empty');
check(rojson_decode(rojson_encode(new stdClass())) == new stdClass(), 'empty object');
check(rojson_decode(rojson_encode([5 => 'a', 7 => 'b']), true) === [5 => 'a', 7 => 'b'], 'array with gaps is an object');
check(rojson_decode(rojson_encode([PHP_INT_MIN, PHP_INT_MAX, 0])) === [PHP_INT_MIN, PHP_INT_MAX, 0], 'extremes');
check(json_encode(new Bytes('hi')) === '"aGk="', 'Bytes in JSON');
if (extension_loaded('gmp')) {
    $large = '1208925819614629174706176';
    check(rojson_decode(rojson_encode([gmp_init(5), gmp_init($large)]))[1]->value === $large, 'GMP');
}
$cycle = new stdClass();
$cycle->self = $cycle;
$unsupported = [
    "\xff",
    ["\xff" => 1],
    [["\xff" => 1], ["\xff" => 2]],
    fopen('php://memory', 'r'),
    static fn () => 1,
    $cycle,
    (static fn () => yield 1)(),
];
foreach ($unsupported as $i => $value) {
    rejects(static fn () => rojson_encode($value), "value $i");
    rejects(static fn () => rojson_encode([['a' => $value]]), "value $i in a list");
}

$photo = random_bytes(200_000);
$b = rojson_encode(['photo' => new Bytes($photo)]);
check(strlen($b) < 200_100 && (string) rojson_decode($b)->photo === $photo, 'photo');

$stream = fopen('php://temp', 'w+b');
Rojson::writeStream($stream, (static function () use ($table) { yield from array_slice($table, 0, 2500); })());
Rojson::writeStream($stream, array_slice($table, 2500), append: true);
$contents = stream_get_contents($stream, null, 0);
rewind($stream);
check(iterator_to_array(Rojson::readStream($stream, true)) === $table, 'stream');
rejects(static fn () => Rojson::decode($contents), 'stream in place of a document');
$truncated = fopen('php://temp', 'w+b');
fwrite($truncated, substr($contents, 0, -1));
rewind($truncated);
rejects(static fn () => iterator_to_array(Rojson::readStream($truncated)), 'truncated stream');

echo 'OK: ', count($kit->valid), ' valid cases, ', count($kit->invalid), ' invalid, ',
    defined('ROJSON_FORMAT') ? "with the extension\n" : "without the extension\n";
