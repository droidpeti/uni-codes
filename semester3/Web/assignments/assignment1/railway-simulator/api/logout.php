<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

require_method('POST');
require_csrf();

logout_user();

send_json(200, ['authenticated' => false]);
