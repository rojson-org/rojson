<?php

declare(strict_types=1);

use Rojson\BigInt;
use Rojson\Bytes;
use Rojson\RojsonException;

extension_loaded('rojson') || exit("load the rojson extension\n");
error_reporting(E_ALL);

function check(bool $ok, string $name): void
{
    if (!$ok) {
        echo "failed: $name\n";
        exit(1);
    }
}

function rejects(callable $f, string $class, string $name): void
{
    try {
        $f();
    } catch (Throwable $e) {
        check($e instanceof $class, "$name: " . get_class($e) . ' ' . $e->getMessage());
        return;
    }
    check(false, "should have been rejected: $name");
}

final class Callback implements JsonSerializable
{
    public function __construct(private Closure $f)
    {
    }

    public function jsonSerialize(): mixed
    {
        return ($this->f)();
    }
}

$round_trip = static fn (mixed $x): mixed => rojson_decode(rojson_encode($x), true);

foreach (['list' => [1, 2], 'object' => ['a' => 1, 'b' => 2]] as $name => $value) {
    $value['z'] = new Callback(static function () use (&$value) {
        for ($i = 0; $i < 1000; $i++) {
            $value["new $i"] = str_repeat('x', 100);
        }
        unset($value['z']);
        gc_collect_cycles();
        return 'end';
    });
    $value['after'] = [str_repeat('y', 50)];
    check($round_trip($value)['z'] === 'end', "$name changed while encoding");
    $value = [&$value, [&$value]];
    rejects(static fn () => rojson_encode($value), RojsonException::class, "$name with a reference to itself");
}
$object = new stdClass();
$object->a = 1;
$object->f = new Callback(static function () use ($object) {
    for ($i = 0; $i < 1000; $i++) {
        $object->{"new $i"} = str_repeat('x', 100);
    }
    unset($object->f, $object->g);
    return [1];
});
$object->g = str_repeat('g', 40);
check($round_trip([$object])[0]['a'] === 1, 'stdClass changed while encoding');
$declared = new class {
    public mixed $a;
    public mixed $b = 'text';
};
$declared->a = new Callback(static function () use ($declared) {
    $declared->a = null;
    $declared->b = [str_repeat('b', 60)];
    return 1;
});
check($round_trip($declared) === ['a' => 1, 'b' => [str_repeat('b', 60)]], 'property changed while encoding');

class Base
{
    public $a = 1;
    protected $b = 2;
    private $c = 3;
    public int $uninitialized;
}
class Child extends Base
{
    public $c = [4];
    public $removed = 5;
    public static $static = 6;

    public function __construct()
    {
        unset($this->removed);
    }
}
check($round_trip([new Child(), new Child()]) === [['a' => 1, 'c' => [4]], ['a' => 1, 'c' => [4]]], 'inherited class');
check($round_trip(new class { private $x = 1; }) === [], 'only private properties');

$nested = new Callback(static fn () => rojson_decode(rojson_encode([['y' => 1], ['y' => 2]]), true));
check($round_trip(['x' => $nested]) === ['x' => [['y' => 1], ['y' => 2]]], 'nested call');

$wrappers = [
    static fn ($x) => $x,
    static fn ($x) => ['a' => $x],
    static fn ($x) => [1, ['b' => [$x]]],
    static fn ($x) => [['c' => 1], ['c' => $x]],
    static fn ($x) => (object) ['d' => $x],
];
foreach ($wrappers as $i => $wrap) {
    $failing = new Callback(static fn () => throw new DomainException('mine'));
    rejects(static fn () => rojson_encode($wrap($failing)), DomainException::class, "exception $i");
}
$endless = new Callback(static function () use (&$endless) { return $endless; });
rejects(static fn () => rojson_encode($endless), RojsonException::class, 'endless jsonSerialize');
$deeper = new Callback(static function () { return [clone $GLOBALS['deeper']]; });
rejects(static fn () => rojson_encode($deeper), RojsonException::class, 'deeper on every call');

$one = 'one';
check($round_trip(['a' => &$one, 'b' => [&$one, &$one]]) === ['a' => 'one', 'b' => ['one', 'one']], 'references');
check($round_trip(new ArrayIterator(['a' => new ArrayIterator([1, 2])])) === ['a' => [1, 2]], 'iterators');
enum Color: string { case Blue = 'blue'; }
enum Level: int { case High = 3; }
enum Pure { case X; }
check($round_trip([Color::Blue, Level::High]) === ['blue', 3], 'enums');
rejects(static fn () => rojson_encode([Pure::X]), RojsonException::class, 'enum without a value');
foreach (['2026-12-30T10:00:00Z', '2026-12-30T10:00:00-03:00', '2026-12-30T10:00:00.120Z', '2026-12-30T10:00:00.123456+05:30'] as $date) {
    check($round_trip(new DateTimeImmutable($date)) === $date, "date $date");
}
rejects(static fn () => rojson_encode(static fn () => 1), RojsonException::class, 'function');
rejects(static fn () => rojson_encode((static fn () => yield 1)()), RojsonException::class, 'generator');
rejects(static fn () => rojson_encode(['a' => STDIN]), RojsonException::class, 'resource');

$b = new Bytes("\0\xff");
check((string) $b === "\0\xff" && $b->data === "\0\xff" && json_encode($b) === '"AP8="', 'Bytes');
check(unserialize(serialize($b)) == $b && (clone $b) == $b && $round_trip([$b, $b])[1] == $b, 'copies of Bytes');
rejects(static fn () => $b->__construct('x'), Error::class, 'constructor called again');
rejects(static function () use ($b) { $b->data = 'x'; }, Error::class, 'readonly property');
rejects(static function () use ($b) { $b->other = 'x'; }, Error::class, 'new property');
$empty = (new ReflectionClass(Bytes::class))->newInstanceWithoutConstructor();
rejects(static fn () => rojson_encode($empty), RojsonException::class, 'uninitialized Bytes');
rejects(static fn () => (string) $empty, Error::class, 'uninitialized Bytes as string');
foreach (['', '-', '01', '-0', '1.5', '1e5', ' 1', "1\n", str_repeat('9', 4301)] as $invalid) {
    rejects(static fn () => new BigInt($invalid), RojsonException::class, "BigInt $invalid");
}
$largest = str_repeat('9', 4300);
check($round_trip(new BigInt('5')) === 5 && (string) $round_trip(new BigInt($largest)) === $largest, 'BigInt');

$deep = 1;
for ($i = 0; $i < 128; $i++) {
    $deep = [$deep];
}
check($round_trip($deep) === $deep, '128 levels');
rejects(static fn () => rojson_encode([$deep]), RojsonException::class, '129 levels');
$deep = 1;
for ($i = 0; $i < 128; $i++) {
    $deep = ['a' => $deep];
}
check($round_trip($deep) === $deep, '128 objects');
rejects(static fn () => rojson_encode(['a' => $deep]), RojsonException::class, '129 objects');

rejects(static fn () => rojson_decode(rojson_encode(['a' => 1]), fields: [[]]), TypeError::class, 'fields');
check(rojson_decode(rojson_encode(['a' => 1, '5' => 2]), true, [5]) === [5 => 2], 'fields with a number');
rejects(static fn () => rojson_decode(rojson_encode([1, 2, 3]), maxValues: -1), RojsonException::class, 'negative limit');
rejects(static fn () => rojson_decode(''), RojsonException::class, 'empty');

if (PHP_VERSION_ID >= 80400) {
    require __DIR__ . '/hostile84.php';
}
echo "OK\n";
