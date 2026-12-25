#!/usr/bin/env bats
# Tests for the message helpers in lib/common.

load test_helper

# Runs one lib/common message helper with the given message, under the C locale
# test_helper sets, and prints every byte it wrote to stdout and stderr as one
# run of hex digits.
# Usage: run_message_bytes <die|info|success|warn> <message>
run_message_bytes() {
    run sh -c '. "$1"; "$2" "$3" 2>&1 | od -An -v -tx1 | tr -d " \n"' sh "${REPO_DIR}/lib/common" "$1" "$2"
}

@test "die writes the UTF-8 bytes of its cross under the C locale" {
    run_message_bytes die m
    [ "${output}" = "0ae29c97206d0a" ]
}

@test "info writes the UTF-8 bytes of its arrow under the C locale" {
    run_message_bytes info m
    [ "${output}" = "0ae28692206d0a" ]
}

@test "success writes the UTF-8 bytes of its tick under the C locale" {
    run_message_bytes success m
    [ "${output}" = "0ae29c93206d0a" ]
}

@test "warn writes the UTF-8 bytes of its warning sign under the C locale" {
    run_message_bytes warn m
    [ "${output}" = "0ae29aa0206d0a" ]
}

@test "a message helper writes a backslash in its message as it is" {
    run_message_bytes warn 'a\0101b'
    [ "${output}" = "0ae29aa020615c30313031620a" ]
}
