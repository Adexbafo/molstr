use bitcoin::{hashes::{sha256,Hash}, secp256k1::{Secp256k1,SecretKey,PublicKey}};
use lightning_invoice::{Currency, InvoiceBuilder,PaymentSecret};
use std::{time::Duration,env,fs};
fn main() {
 let args:Vec<String> = env::args().collect();
 let request=fs::read(&args[1]).unwrap();
 let amount=args[2].parse::<u64>().unwrap();
 let currency=if args[3]=="testnet" {Currency::BitcoinTestnet} else {Currency::Bitcoin};
 let preimage_byte=if args.get(4).map(String::as_str)==Some("66") {0x66} else {0x55};
 let hash=sha256::Hash::hash(&request);let secp=Secp256k1::new();let sk=SecretKey::from_slice(&[1;32]).unwrap();
 let pk=PublicKey::from_secret_key(&secp,&sk);
 let invoice=InvoiceBuilder::new(currency).description_hash(hash).amount_milli_satoshis(amount)
 .payment_hash(sha256::Hash::hash(&[preimage_byte;32])).payment_secret(PaymentSecret([3;32]))
 .duration_since_epoch(Duration::from_secs(1700000002)).min_final_cltv_expiry_delta(18).payee_pub_key(pk)
 .build_signed(|h| secp.sign_ecdsa_recoverable(h,&sk)).unwrap();
 println!("{}",invoice);
}
