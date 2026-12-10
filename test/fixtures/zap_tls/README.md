# Local test TLS certificate

`test-cert.pem` and `test-only-key.pem` are a deliberately public, self-signed
fixture for the fake local HTTPS provider in the Flutter tests. This key is not
a secret and must **never** be used to sign an app, secure a real service, or
protect any account. The test-only certificate is trusted only by an explicitly
constructed test security context, never by the production transport.
