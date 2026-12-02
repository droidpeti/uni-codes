<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

$method = require_method('GET', 'POST', 'DELETE');
$user = require_login();

if ($method !== 'GET') {
    require_csrf();
}

$userId = $user['id'];
$requestedId = array_key_exists('id', $_GET) ? validate_query_int($_GET['id'], 1, 999999999) : null;

if ($method === 'GET') {
    $store = store_read('states', SAVES_DEFAULT);
    $saveId = locate_save_id($store, $userId, $requestedId);
    if ($saveId === null) {
        throw new ApiException(404, 'Nincs mentett játékállás.');
    }
    $save = $store['saves'][$saveId];
    send_json(200, [
        'id' => $saveId,
        'savedAt' => (string)$save['saved_at'],
        'state' => state_for_output((array)$save['state']),
    ]);
}

if ($method === 'POST') {
    $state = validate_state(read_json_body()['state'] ?? null, $user['username']);
    [$status, $saveId, $savedAt] = store_update('states', SAVES_DEFAULT, function (array &$store) use ($userId, $requestedId, $state): array {
        $saveId = locate_save_id($store, $userId, $requestedId);
        $status = 200;
        if ($saveId === null) {
            $saveId = (int)$store['next_id'];
            $store['next_id'] = $saveId + 1;
            $status = 201;
        }
        $savedAt = gmdate('c');
        $store['saves'][$saveId] = [
            'id' => $saveId,
            'owner_id' => $userId,
            'saved_at' => $savedAt,
            'state' => $state,
        ];
        return [$status, $saveId, $savedAt];
    });
    send_json($status, ['id' => $saveId, 'savedAt' => $savedAt]);
}

$deletedId = store_update('states', SAVES_DEFAULT, function (array &$store) use ($userId, $requestedId): int {
    $saveId = locate_save_id($store, $userId, $requestedId);
    if ($saveId === null) {
        throw new ApiException(404, 'Nincs törölhető mentés.');
    }
    unset($store['saves'][$saveId]);
    return $saveId;
});

send_json(200, ['deleted' => true, 'id' => $deletedId]);
