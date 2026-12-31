<?php

use Illuminate\Http\Request;
use Illuminate\Support\Facades\Route;
use Rojson\Rojson;
use Rojson\RojsonException;

Route::get('/orders', function (Request $request) {
    $orders = [
        ['id' => 1, 'customer' => ['name' => 'Kelly'], 'total' => 59.9],
        ['id' => 2, 'customer' => ['name' => 'Lucas'], 'total' => 12.5],
    ];

    if (! str_contains($request->header('Accept', ''), Rojson::CONTENT_TYPE)) {
        return response()->json($orders)->header('Vary', 'Accept');
    }

    return response(rojson_encode($orders))
        ->header('Content-Type', Rojson::CONTENT_TYPE)
        ->header('Vary', 'Accept');
});

Route::post('/orders', function (Request $request) {
    $body = $request->getContent();
    abort_if(strlen($body) > 10 << 20, 413);

    try {
        $received = rojson_decode($body, true, maxValues: 200_000, maxBytes: 20_000_000);
    } catch (RojsonException) {
        abort(400, 'invalid content');
    }

    abort_unless(is_array($received) && array_is_list($received), 400, 'expected a list of orders');

    return response(rojson_encode(['received' => count($received)]))
        ->header('Content-Type', Rojson::CONTENT_TYPE);
});
