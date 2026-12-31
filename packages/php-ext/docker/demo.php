<?php

declare(strict_types=1);

ini_set('memory_limit', '2G');
require '/rojson/packages/php/src/functions.php';
spl_autoload_register(static function (string $class): void {
    if (str_starts_with($class, 'Rojson\\')) {
        require '/rojson/packages/php/src/' . substr($class, 7) . '.php';
    }
});

if (isset($argv[1])) {
    $text = @file_get_contents($argv[1]);
    if ($text === false) {
        fwrite(STDERR, "File not found: $argv[1]. Put it in the docker/ folder.\n");
        exit(1);
    }
    try {
        $data = json_decode($text, false, 512, JSON_THROW_ON_ERROR);
    } catch (JsonException $e) {
        fwrite(STDERR, "$argv[1] is not valid JSON: {$e->getMessage()}\n");
        exit(1);
    }
    $title = basename($argv[1]);
} else {
    mt_srand(1);
    $products = ['Mug', 'T-shirt', 'Notebook', 'Backpack', 'Bottle'];
    $data = [];
    for ($i = 1; $i <= 20_000; $i++) {
        $items = [];
        for ($k = mt_rand(1, 4); $k; $k--) {
            $items[] = (object) [
                'product' => $products[mt_rand(0, 4)],
                'quantity' => mt_rand(1, 5),
                'price' => mt_rand(990, 19990) / 100,
            ];
        }
        $data[] = (object) [
            'id' => $i,
            'customer' => (object) ['name' => 'Customer ' . mt_rand(1, 3000), 'country' => ['US', 'DE', 'JP'][mt_rand(0, 2)]],
            'created_at' => gmdate('Y-m-d\TH:i:s\Z', 1_798_000_000 + 60 * $i),
            'items' => $items,
        ];
    }
    $title = '20,000 orders';
}

function best_time(callable $f): float
{
    $best = INF;
    $end = hrtime(true) + 500_000_000;
    do {
        $start = hrtime(true);
        $result = $f();
        $best = min($best, (hrtime(true) - $start) / 1e6);
        unset($result);
    } while (hrtime(true) < $end);
    return $best;
}

$flags = JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_PRESERVE_ZERO_FRACTION;
$json = json_encode($data, $flags);
$zlib = gzcompress($json);
$rojson = rojson_encode($data);
$field = is_array($data) && ($data[0] ?? null) instanceof stdClass ? array_key_first((array) $data[0]) : null;

$rows = [
    ['JSON', strlen($json), best_time(fn () => json_encode($data, $flags)), best_time(fn () => json_decode($json))],
    [
        'JSON + zlib',
        strlen($zlib),
        best_time(fn () => gzcompress(json_encode($data, $flags))),
        best_time(fn () => json_decode(gzuncompress($zlib))),
    ],
    ['ROJSON, extension', strlen($rojson), best_time(fn () => rojson_encode($data)), best_time(fn () => rojson_decode($rojson))],
];
if ($field !== null) {
    $time = best_time(fn () => rojson_decode($rojson, fields: [(string) $field]));
    $rows[] = ["ROJSON, only \"$field\"", strlen($rojson), null, $time];
}
$pure = Rojson\Encoder::encode($data, true);
$decode = fn () => Rojson\Decoder::decode($pure, false, null, Rojson\Rojson::MAX_VALUES, Rojson\Rojson::MAX_BYTES);
$rows[] = ['ROJSON, no extension', strlen($pure), best_time(fn () => Rojson\Encoder::encode($data, true)), best_time($decode)];

$pad = static fn (string $s, int $n): string => $s . str_repeat(' ', max(0, $n - preg_match_all('/./us', $s)));
$ms = static fn (?float $x): string => $x === null ? '-' : number_format($x, $x < 10 ? 3 : 1) . ' ms';
echo 'PHP ', PHP_VERSION, ', rojson extension ', phpversion('rojson'), "\n$title\n\n";
echo $pad('Format', 24), sprintf("%12s%14s%14s\n", 'Bytes', 'Encode', 'Decode');
foreach ($rows as [$format, $bytes, $encode, $decode]) {
    echo $pad($format, 24), sprintf("%12s%14s%14s\n", number_format($bytes), $ms($encode), $ms($decode));
}
echo "\nSame data after decoding: ", rojson_decode($rojson) == $data && rojson_decode($pure) == $data ? 'yes' : 'NO', "\n";
