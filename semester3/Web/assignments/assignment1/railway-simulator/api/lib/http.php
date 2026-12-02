<?php
declare(strict_types=1);

const MAX_BODY_BYTES = 65536;

final class ApiException extends RuntimeException
{
    public function __construct(public readonly int $status, string $message)
    {
        parent::__construct($message);
    }
}

function esc(string $value): string
{
    return htmlspecialchars($value, ENT_QUOTES, 'UTF-8');
}

function send_json(int $status, array $payload): never
{
    http_response_code($status);
    header('Content-Type: application/json; charset=utf-8');
    echo json_encode($payload, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    exit;
}

function handle_uncaught(Throwable $error): void
{
    if ($error instanceof ApiException) {
        send_json($error->status, ['hiba' => $error->getMessage()]);
    }
    error_log(sprintf('%s: %s in %s:%d', $error::class, $error->getMessage(), $error->getFile(), $error->getLine()));
    send_json(500, ['hiba' => 'Belső szerverhiba. Próbáld újra később.']);
}

function require_method(string ...$allowed): string
{
    $method = strtoupper((string)($_SERVER['REQUEST_METHOD'] ?? 'GET'));
    if (!in_array($method, $allowed, true)) {
        header('Allow: ' . implode(', ', $allowed));
        throw new ApiException(405, 'Ez a művelet ezzel a metódussal nem érhető el.');
    }
    return $method;
}

function read_json_body(): array
{
    $contentType = strtolower((string)($_SERVER['CONTENT_TYPE'] ?? ''));
    if (!str_starts_with($contentType, 'application/json')) {
        throw new ApiException(400, 'A kérés törzse csak JSON lehet.');
    }
    $raw = file_get_contents('php://input', false, null, 0, MAX_BODY_BYTES + 1);
    if ($raw === false || $raw === '') {
        throw new ApiException(400, 'Üres kérés.');
    }
    if (strlen($raw) > MAX_BODY_BYTES) {
        throw new ApiException(400, 'A kérés túl nagy.');
    }
    try {
        $data = json_decode($raw, true, 32, JSON_THROW_ON_ERROR);
    } catch (JsonException) {
        throw new ApiException(400, 'Érvénytelen JSON.');
    }
    if (!is_array($data) || array_is_list($data)) {
        throw new ApiException(400, 'A kérés törzse JSON objektum kell legyen.');
    }
    return $data;
}

function csrf_token(): string
{
    if (!isset($_SESSION['csrf']) || !is_string($_SESSION['csrf']) || $_SESSION['csrf'] === '') {
        $_SESSION['csrf'] = bin2hex(random_bytes(32));
    }
    return $_SESSION['csrf'];
}

function rotate_csrf_token(): string
{
    $_SESSION['csrf'] = bin2hex(random_bytes(32));
    return $_SESSION['csrf'];
}

function require_csrf(): void
{
    $sent = $_SERVER['HTTP_X_CSRF_TOKEN'] ?? '';
    $known = $_SESSION['csrf'] ?? '';
    if (!is_string($sent) || !is_string($known) || $known === '' || !hash_equals($known, $sent)) {
        throw new ApiException(403, 'Érvénytelen vagy hiányzó CSRF-token.');
    }
}
