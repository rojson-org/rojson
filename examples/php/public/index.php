<?php

require __DIR__ . '/../vendor/autoload.php';

use Rojson\Rojson;
use Rojson\RojsonException;

const MAX_SIZE = 10 << 20;

function reject(int $status, string $error): never
{
    http_response_code($status);
    header('Content-Type: application/json');
    exit(json_encode(['error' => $error], JSON_UNESCAPED_UNICODE));
}

$orders = [
    ['id' => 1, 'customer' => ['name' => 'Kelly'], 'total' => 59.9],
    ['id' => 2, 'customer' => ['name' => 'Lucas'], 'total' => 12.5],
];

if (parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH) !== '/orders') {
    reject(404, 'not found');
}

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $body = file_get_contents('php://input', length: MAX_SIZE + 1);
    if (max(strlen($body), (int) ($_SERVER['CONTENT_LENGTH'] ?? 0)) > MAX_SIZE) {
        reject(413, 'content above 10 MB');
    }
    try {
        $received = rojson_decode($body, true, maxValues: 200_000, maxBytes: 20_000_000);
    } catch (RojsonException) {
        reject(400, 'invalid content');
    }
    if (!is_array($received) || !array_is_list($received)) {
        reject(400, 'expected a list of orders');
    }
    header('Content-Type: ' . Rojson::CONTENT_TYPE);
    echo rojson_encode(['received' => count($received)]);
    exit;
}

header('Vary: Accept');
if (str_contains($_SERVER['HTTP_ACCEPT'] ?? '', Rojson::CONTENT_TYPE)) {
    header('Content-Type: ' . Rojson::CONTENT_TYPE);
    echo rojson_encode($orders);
} else {
    header('Content-Type: application/json');
    echo json_encode($orders);
}
