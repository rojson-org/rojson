<?php

$object = new class {
    public string $name = 'kelly' { get => ucfirst($this->name); }
    public string $greeting { get => "$this->name!"; }
    public string $write_only { set { } }
    public private(set) int $n = 3;
    private int $secret = 1;
};
check($round_trip($object) === ['name' => 'Kelly', 'greeting' => 'Kelly!', 'n' => 3], 'property hooks');
$object = new class {
    public string $broken { get => throw new DomainException('mine'); }
};
rejects(static fn () => rojson_encode([$object]), DomainException::class, 'exception in a hook');

class Lazy
{
    public int $a = 1;
}
$reflection = new ReflectionClass(Lazy::class);
$ghost = $reflection->newLazyGhost(static function (Lazy $x) { $x->a = 2; });
check($round_trip($ghost) === ['a' => 2], 'lazy ghost');
$proxy = $reflection->newLazyProxy(static function () { $x = new Lazy(); $x->a = 3; return $x; });
check($round_trip($proxy) === ['a' => 3], 'lazy proxy');
$ghost = $reflection->newLazyGhost(static fn () => throw new DomainException('mine'));
rejects(static fn () => rojson_encode($ghost), DomainException::class, 'exception in a lazy object');
