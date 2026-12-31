<?php

require __DIR__ . '/vendor/autoload.php';

use Rojson\Rojson;

$url = 'http://localhost:8000/orders';

$bytes = file_get_contents($url, context: stream_context_create(['http' => [
    'header' => 'Accept: ' . Rojson::CONTENT_TYPE,
]]));
$orders = rojson_decode($bytes);
echo $orders[0]->customer->name, "\n";

$bytes = file_get_contents($url, context: stream_context_create(['http' => [
    'method' => 'POST',
    'header' => 'Content-Type: ' . Rojson::CONTENT_TYPE,
    'content' => rojson_encode($orders),
]]));
echo rojson_decode($bytes)->received, "\n";
