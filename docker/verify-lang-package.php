<?php

/**
 * Build-time guard for the May 2026 laravel-lang supply-chain attack.
 *
 * The lock file pins commit 5a6a3e7 (2023-07-25), which was verified to be
 * clean. Fail the build if Composer ever resolves this package to another
 * commit. The Dockerfile additionally checks for attack artefacts
 * (src/helpers.php and the flipboxstudio.info C2 domain).
 */

$installed = json_decode(file_get_contents('vendor/composer/installed.json'), true);
$packages = $installed['packages'] ?? $installed;

foreach ($packages as $package) {
    if (($package['name'] ?? '') !== 'laravel-lang/lang') {
        continue;
    }

    $reference = $package['source']['reference'] ?? '';
    if ($reference !== '5a6a3e7751a91dec3ee7d69c12db4690643d59a0') {
        fwrite(STDERR, "laravel-lang/lang: unexpected commit {$reference}\n");
        exit(1);
    }

    exit(0);
}

fwrite(STDERR, "laravel-lang/lang: not installed\n");
exit(1);
