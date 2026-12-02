<?php
declare(strict_types=1);

function assert_owner(array $record, int $userId): void
{
    if ((int)($record['owner_id'] ?? 0) !== $userId) {
        throw new ApiException(403, 'Ez a mentés nem a te fiókodhoz tartozik.');
    }
}

function locate_save_id(array $store, int $userId, ?int $requestedId): ?int
{
    $saves = is_array($store['saves'] ?? null) ? $store['saves'] : [];
    if ($requestedId !== null) {
        $target = $saves[$requestedId] ?? null;
        if (!is_array($target)) {
            throw new ApiException(404, 'A megadott mentés nem létezik.');
        }
        assert_owner($target, $userId);
        return $requestedId;
    }
    foreach ($saves as $id => $save) {
        if (is_array($save) && (int)($save['owner_id'] ?? 0) === $userId) {
            return (int)$id;
        }
    }
    return null;
}

function state_for_output(array $state): array
{
    foreach (['switches', 'signals', 'outcomes'] as $key) {
        $state[$key] = (object)($state[$key] ?? []);
    }
    return $state;
}
