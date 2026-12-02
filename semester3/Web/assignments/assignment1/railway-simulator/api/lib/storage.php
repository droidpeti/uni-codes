<?php
declare(strict_types=1);

const STORE_GUARD = "<?php http_response_code(404); exit; ?>\n";
const USERS_DEFAULT = ['next_id' => 1, 'users' => []];
const SCORES_DEFAULT = ['easy' => [], 'medium' => [], 'hard' => []];
const SAVES_DEFAULT = ['next_id' => 1, 'saves' => []];

function store_directory(): string
{
    $directory = dirname(__DIR__, 2) . DIRECTORY_SEPARATOR . 'data';
    if (!is_dir($directory) && !mkdir($directory, 0775, true) && !is_dir($directory)) {
        throw new RuntimeException('Data directory is not available');
    }
    return $directory;
}

function store_path(string $name): string
{
    return store_directory() . DIRECTORY_SEPARATOR . $name . '.json.php';
}

function store_decode(string $raw, array $default): array
{
    if ($raw === '') {
        return $default;
    }
    if (!str_starts_with($raw, STORE_GUARD)) {
        throw new RuntimeException('Storage file is corrupted');
    }
    $decoded = json_decode(substr($raw, strlen(STORE_GUARD)), true);
    if (!is_array($decoded)) {
        throw new RuntimeException('Storage file is corrupted');
    }
    return $decoded + $default;
}

function store_read(string $name, array $default): array
{
    $path = store_path($name);
    if (!is_file($path)) {
        return $default;
    }
    $handle = fopen($path, 'rb');
    if ($handle === false) {
        throw new RuntimeException('Storage is not readable');
    }
    try {
        if (!flock($handle, LOCK_SH)) {
            throw new RuntimeException('Storage lock failed');
        }
        $raw = stream_get_contents($handle);
        return store_decode($raw === false ? '' : $raw, $default);
    } finally {
        flock($handle, LOCK_UN);
        fclose($handle);
    }
}

function store_update(string $name, array $default, callable $mutator): mixed
{
    $handle = fopen(store_path($name), 'c+b');
    if ($handle === false) {
        throw new RuntimeException('Storage is not writable');
    }
    try {
        if (!flock($handle, LOCK_EX)) {
            throw new RuntimeException('Storage lock failed');
        }
        $raw = stream_get_contents($handle);
        $data = store_decode($raw === false ? '' : $raw, $default);
        $result = $mutator($data);
        $encoded = json_encode($data, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE);
        $written = ftruncate($handle, 0) && rewind($handle) && fwrite($handle, STORE_GUARD . $encoded) !== false && fflush($handle);
        if (!$written) {
            throw new RuntimeException('Storage write failed');
        }
        return $result;
    } finally {
        flock($handle, LOCK_UN);
        fclose($handle);
    }
}
