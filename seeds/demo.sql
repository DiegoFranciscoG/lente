-- Demo data for a LENTE project. Everything here is fictitious: the hashes
-- are made up, the files are synthetic samples and no real person or
-- third-party binary is referenced.

INSERT INTO target
    (id, path, sha256, size_bytes, detected_type, origin, protection, first_seen_at, last_analyzed_at)
VALUES
    (1, 'samples/checksum-x86_64',
        '3081719234dd2cab29e54d8004e9cc831a08e1105bf693c9c0be9246a6823b7c',
        664664, 'elf64-x86-64', 'own', 'none',
        '2026-11-16T14:02:11Z', '2026-11-16T14:02:12Z'),
    (2, 'samples/tiles.mfmt',
        '5f08c095a1e4646caa8e182fcc8c694363d2cb6aefe02e644461d9a164e5d2be',
        4132, 'mfmt-image', 'public_format', 'none',
        '2026-11-16T14:10:40Z', '2026-11-16T14:10:41Z'),
    (3, 'samples/vault.bin',
        '5ccdde626cb121a0b11340a10c594a5d5fb5691d0000a02feaadbf81f4553007',
        2048, NULL, 'own', 'encrypted',
        '2026-11-16T14:21:03Z', NULL);

INSERT INTO map_run
    (id, target_id, map_name, map_version, map_sha256, engine_version,
     status, error_offset, error_message, ran_at)
VALUES
    (1, 1, 'elf', '0.1.0',
        '88a755a366c5ccfee820c32d2d71ecad63b710d93b02067ddec65d2d88796f52',
        '0.1.0', 'ok', NULL, NULL, '2026-11-16T14:02:12Z'),
    (2, 2, 'mfmt', '0.1.0',
        '095275ee74339550a230e2223713d604657256196f0a80fdede8e3ea0df510f9',
        '0.1.0', 'partial', 36,
        'array "pixels" needs 4160 bytes but only 4096 remain',
        '2026-11-16T14:10:41Z');

INSERT INTO annotation
    (id, target_id, byte_offset, byte_length, label, comment, author, created_at, updated_at)
VALUES
    (1, 1, 0, 4, 'magic', 'ELF signature: 7F 45 4C 46', 'analyst-01',
        '2026-11-16T14:03:30Z', '2026-11-16T14:03:30Z'),
    (2, 1, 18, 2, 'e_machine', 'EM_X86_64 (62)', 'analyst-01',
        '2026-11-16T14:04:02Z', '2026-11-16T14:05:47Z'),
    (3, 2, 4, 2, 'version', 'Version 2 adds the channels byte', '',
        '2026-11-16T14:12:15Z', '2026-11-16T14:12:15Z');

INSERT INTO finding
    (id, target_id, kind, severity, byte_offset, byte_length, detail, found_at)
VALUES
    (1, 1, 'string', 'info', 8208, 5, 'LENTE', '2026-11-16T14:02:12Z'),
    (2, 2, 'embedded_format', 'review', 36, 8, 'PNG signature inside the pixel data',
        '2026-11-16T14:10:41Z'),
    (3, 2, 'high_entropy', 'info', 1024, 512, 'entropy 7.91 bits per byte',
        '2026-11-16T14:10:41Z');
