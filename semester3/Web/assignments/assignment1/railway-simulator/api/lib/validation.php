<?php
declare(strict_types=1);

const LEVEL_IDS = ['easy', 'medium', 'hard'];
const MIN_FINISH_TIME = ['easy' => 35.0, 'medium' => 18.0, 'hard' => 14.0];
const TRAIN_COLORS = ['blue', 'orange', 'green', 'purple'];
const TRAIN_OUTCOMES = ['ok', 'wrong', 'derail'];
const SIGNAL_STATES = ['red', 'green'];
const SAVE_VERSION = 1;
const MAX_TRAINS = 12;
const ID_PATTERN = '/^[A-Za-z0-9]{1,4}$/';
const TRAIN_ID_PATTERN = '/^T[0-9]{1,2}$/';
const EDGE_ID_PATTERN = '/^[a-z0-9]{1,4}$/';

function bad_request(string $message): ApiException
{
    return new ApiException(400, $message);
}

function validate_username(mixed $value): string
{
    if (!is_string($value)) {
        throw bad_request('A felhasználónév kötelező.');
    }
    $username = trim($value);
    if (preg_match('/^[\p{L}\p{N}_.-]{3,24}$/u', $username) !== 1) {
        throw bad_request('A felhasználónév 3–24 karakter lehet: betű, szám, pont, kötőjel vagy aláhúzás.');
    }
    return $username;
}

function validate_password(mixed $value): string
{
    if (!is_string($value) || strlen($value) < 8 || strlen($value) > 72) {
        throw bad_request('A jelszó 8–72 karakter hosszú legyen.');
    }
    return $value;
}

function validate_level_id(mixed $value): string
{
    if (!is_string($value) || !in_array($value, LEVEL_IDS, true)) {
        throw bad_request('Ismeretlen pálya.');
    }
    return $value;
}

function validate_number(mixed $value, string $label, float $min, float $max): int|float
{
    if ((!is_int($value) && !is_float($value)) || $value < $min || $value > $max) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_int(mixed $value, string $label, int $min, int $max): int
{
    if (!is_int($value) || $value < $min || $value > $max) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_bool(mixed $value, string $label): bool
{
    if (!is_bool($value)) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_text(mixed $value, string $label, string $pattern): string
{
    if (!is_string($value) || preg_match($pattern, $value) !== 1) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_choice(mixed $value, array $choices, string $label): string
{
    if (!is_string($value) || !in_array($value, $choices, true)) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_map(mixed $value, string $label, int $maxItems): array
{
    if (!is_array($value) || count($value) > $maxItems || ($value !== [] && array_is_list($value))) {
        throw bad_request("Érvénytelen szerkezet: {$label}.");
    }
    return $value;
}

function validate_list(mixed $value, string $label, int $maxItems): array
{
    if (!is_array($value) || !array_is_list($value) || count($value) > $maxItems) {
        throw bad_request("Érvénytelen szerkezet: {$label}.");
    }
    return $value;
}

function validate_query_int(mixed $value, int $min, int $max): int
{
    if (!is_string($value) || preg_match('/^[0-9]{1,9}$/', $value) !== 1) {
        throw bad_request('Érvénytelen paraméter.');
    }
    $number = (int)$value;
    if ($number < $min || $number > $max) {
        throw bad_request('Érvénytelen paraméter.');
    }
    return $number;
}

function validate_score_submission(array $body): array
{
    $levelId = validate_level_id($body['levelId'] ?? null);
    $time = validate_number($body['time'] ?? null, 'idő', 0.0, 86400.0);
    $errors = validate_int($body['errors'] ?? null, 'hibapont', 0, 100);
    if ($time < MIN_FINISH_TIME[$levelId]) {
        throw bad_request('Ez az időeredmény ezen a pályán nem lehetséges.');
    }
    return ['level' => $levelId, 'time' => round((float)$time, 1), 'errors' => $errors];
}

function validate_state(mixed $raw, string $username): array
{
    if (!is_array($raw)) {
        throw bad_request('Hiányzó játékállás.');
    }
    if (($raw['version'] ?? null) !== SAVE_VERSION) {
        throw bad_request('Nem támogatott mentésverzió.');
    }

    $switches = [];
    foreach (validate_map($raw['switches'] ?? null, 'váltók', 8) as $id => $position) {
        $key = validate_text((string)$id, 'váltó azonosító', ID_PATTERN);
        $switches[$key] = validate_int($position, 'váltóállás', 0, 3);
    }

    $signals = [];
    foreach (validate_map($raw['signals'] ?? null, 'jelzők', 12) as $id => $signalState) {
        $key = validate_text((string)$id, 'jelző azonosító', ID_PATTERN);
        $signals[$key] = validate_choice($signalState, SIGNAL_STATES, 'jelzőállás');
    }

    $spawned = [];
    foreach (validate_list($raw['spawned'] ?? null, 'indított vonatok', MAX_TRAINS) as $id) {
        $spawned[] = validate_text($id, 'vonat azonosító', TRAIN_ID_PATTERN);
    }

    $outcomes = [];
    foreach (validate_map($raw['outcomes'] ?? null, 'eredmények', MAX_TRAINS) as $id => $outcome) {
        $key = validate_text((string)$id, 'vonat azonosító', TRAIN_ID_PATTERN);
        $outcomes[$key] = validate_choice($outcome, TRAIN_OUTCOMES, 'eredmény');
    }

    $trains = [];
    foreach (validate_list($raw['trains'] ?? null, 'szerelvények', MAX_TRAINS) as $train) {
        if (!is_array($train)) {
            throw bad_request('Érvénytelen szerelvény.');
        }
        $trains[] = [
            'id' => validate_text($train['id'] ?? null, 'vonat azonosító', TRAIN_ID_PATTERN),
            'color' => validate_choice($train['color'] ?? null, TRAIN_COLORS, 'szín'),
            'destination' => validate_text($train['destination'] ?? null, 'célállomás', ID_PATTERN),
            'speed' => validate_number($train['speed'] ?? null, 'sebesség', 0.0, 500.0),
            'currentSpeed' => validate_number($train['currentSpeed'] ?? null, 'aktuális sebesség', 0.0, 500.0),
            'edgeId' => validate_text($train['edgeId'] ?? null, 'vágányszakasz', EDGE_ID_PATTERN),
            'dist' => validate_number($train['dist'] ?? null, 'pozíció', 0.0, 5000.0),
            'x' => validate_number($train['x'] ?? null, 'x koordináta', -100.0, 2000.0),
            'y' => validate_number($train['y'] ?? null, 'y koordináta', -100.0, 2000.0),
            'heading' => validate_number($train['heading'] ?? null, 'haladási irány', -10.0, 10.0),
            'braked' => validate_bool($train['braked'] ?? null, 'fékezés'),
        ];
    }

    return [
        'version' => SAVE_VERSION,
        'playerName' => $username,
        'levelId' => validate_level_id($raw['levelId'] ?? null),
        'time' => validate_number($raw['time'] ?? null, 'játékidő', 0.0, 86400.0),
        'switches' => $switches,
        'signals' => $signals,
        'spawned' => $spawned,
        'outcomes' => $outcomes,
        'delivered' => validate_int($raw['delivered'] ?? null, 'célba ért vonatok', 0, 50),
        'errors' => validate_int($raw['errors'] ?? null, 'hibák', 0, 50),
        'derailments' => validate_int($raw['derailments'] ?? null, 'kisiklások', 0, 50),
        'trains' => $trains,
    ];
}
