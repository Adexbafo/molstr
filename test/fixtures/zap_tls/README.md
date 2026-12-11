# Local test TLS certificates

`test-cert.pem` / `test-only-key.pem` (`zaptest.example.org`) and
`test-callback-cert.pem` / `test-callback-only-key.pem` (`callback.example.net`)
are deliberately public, self-signed fixtures for local HTTPS discovery and
cross-host callback tests. These keys are not secrets and must **never** be used
to sign an app, secure a real service, or protect any account. Test certificates
are trusted only by explicitly constructed test security contexts, never by the
production transport.
