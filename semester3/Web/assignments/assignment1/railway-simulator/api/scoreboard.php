<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

const SCORE_LIMIT = 50;
const DEFAULT_PAGE_SIZE = 10;

function score_sort_key(array $entry): array
{
    return [(int)((int)$entry['errors'] > 0), (float)$entry['time'], (int)$entry['errors'], (string)$entry['date']];
}

function compare_scores(array $first, array $second): int
{
    return score_sort_key($first) <=> score_sort_key($second);
}

function public_score(array $entry): array
{
    return [
        'name' => esc((string)$entry['name']),
        'time' => (float)$entry['time'],
        'errors' => (int)$entry['errors'],
        'date' => (string)$entry['date'],
    ];
}

function level_entries(array $store, string $levelId): array
{
    return is_array($store[$levelId] ?? null) ? array_values($store[$levelId]) : [];
}

$method = require_method('GET', 'POST');

if ($method === 'GET') {
    $levelId = validate_level_id($_GET['level'] ?? null);
    $limit = array_key_exists('limit', $_GET) ? validate_query_int($_GET['limit'], 1, SCORE_LIMIT) : DEFAULT_PAGE_SIZE;
    $entries = level_entries(store_read('scoreboard', SCORES_DEFAULT), $levelId);
    usort($entries, 'compare_scores');
    send_json(200, [
        'level' => $levelId,
        'entries' => array_map('public_score', array_slice($entries, 0, $limit)),
    ]);
}

$user = require_login();
require_csrf();

$submission = validate_score_submission(read_json_body());
$entry = [
    'id' => bin2hex(random_bytes(6)),
    'user_id' => $user['id'],
    'name' => $user['username'],
    'time' => $submission['time'],
    'errors' => $submission['errors'],
    'date' => gmdate('c'),
];

$rank = store_update('scoreboard', SCORES_DEFAULT, function (array &$store) use ($entry, $submission): ?int {
    $entries = level_entries($store, $submission['level']);
    $entries[] = $entry;
    usort($entries, 'compare_scores');
    $entries = array_slice($entries, 0, SCORE_LIMIT);
    $store[$submission['level']] = $entries;
    foreach ($entries as $index => $candidate) {
        if ($candidate['id'] === $entry['id']) {
            return $index + 1;
        }
    }
    return null;
});

send_json(201, ['level' => $submission['level'], 'rank' => $rank]);
