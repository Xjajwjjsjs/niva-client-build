#!/bin/sh
set -eu
umask 077
bin="$(realpath "$1")"
tmp=$(mktemp -d)
cd "$tmp"
trap 'kill ${a:-} ${b:-} ${c:-} ${d:-} 2>/dev/null || true; cd /; find "$tmp" -type f -delete; rmdir "$tmp"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out test-ca.pem -days 1 -subj /CN=Test-CA -addext basicConstraints=critical,CA:TRUE 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -keyout test.key -out test.csr -subj /CN=localhost 2>/dev/null
printf '%s\n' 'subjectAltName=DNS:localhost' 'basicConstraints=critical,CA:FALSE' 'extendedKeyUsage=serverAuth' >ext
openssl x509 -req -in test.csr -CA test-ca.pem -CAkey ca.key -CAcreateserial -out test.pem -days 1 -extfile ext 2>/dev/null
openssl x509 -req -in test.csr -signkey test.key -out unknown.pem -days 1 -extfile ext 2>/dev/null
openssl s_server -www -accept 127.0.0.1:19443 -key test.key -cert test.pem >/dev/null 2>&1 & a=$!
openssl s_server -www -accept 127.0.0.1:19444 -key test.key -cert unknown.pem >/dev/null 2>&1 & b=$!
openssl s_server -www -accept 127.0.0.1:19445 -key test.key -cert test.pem >/dev/null 2>&1 & c=$!
redirect() {
    printf 'HTTP/1.1 307 Temporary Redirect\r\nLocation: %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n' "$2" >"$1"
}
redirect port https://localhost:19443/
redirect host https://127.0.0.1:19446/ok
redirect downgrade http://localhost:19446/ok
redirect loop /loop
redirect same /ok
printf 'HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\ndone' >ok
openssl s_server -HTTP -accept 127.0.0.1:19446 -key test.key -cert test.pem >/dev/null 2>&1 & d=$!
sleep 1
kill -0 "$d"
kill -0 "$a"; kill -0 "$b"; kill -0 "$c"
"$bin"
