# Public zap-validation test fixtures

These files contain public, test-only keys and values. Never use the private
keys, payment secret, preimage, or invoices for real payments.

* `target.json` was signed by test key `11` repeated 32 bytes.
* `request.json` was signed by test key `44` repeated 32 bytes. Its **exact
  bytes**, including field order, are the invoice's SHA-256 description input.
* `lnurl-*` and `provider-P-*` are additional signed requests and matching
  invoices for optional-tag consistency tests.
* The invoices were generated using Lightning Dev Kit `lightning-invoice`
  0.34.2 and rust-bitcoin 0.32.102; `generate_invoice.rs` is the generator. It
  uses public test node key `01` repeated 32 bytes, a payment secret of `03`
  repeated 32 bytes, and a preimage of `55` repeated 32 bytes except for
  `invoice-other-hash.txt`, which uses `66` repeated 32 bytes. Do not reuse.
* `invoice.txt` commits to `request.json`, amount 21000 msat, Bitcoin mainnet;
  `wrong-amount.txt` commits to 22000 msat, `wrong-description.txt` to a
  different string, and `testnet.txt` to Bitcoin testnet. All are genuinely
  signed and expired today. Tests check expiry at the provider-signed receipt
  timestamp, not against the current wall clock.

To regenerate, add the generator as a Rust Cargo example with dependencies
`lightning-invoice = 0.34.2` and `bitcoin = 0.32.102`, then run it with the
request file, amount in millisatoshis, and `main` or `testnet`; add `66` as
a fourth argument to use the alternate preimage. Signing the
request again changes its signature and thus the exact description hash.
