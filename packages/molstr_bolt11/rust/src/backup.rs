//! Opt-in local hybrid recovery envelope, not a Nostr protocol extension.
//! Secrets: ML-KEM-768 seed + independent X25519 key, held separately from
//! ciphertext. HKDF-SHA256 combines both shared secrets; AES-256-GCM binds the
//! complete fixed-size header. No password, weak KDF, network or fallback.
use aes_gcm::{aead::{Aead, Payload}, Aes256Gcm, KeyInit, Nonce};
use hkdf::Hkdf;
use ml_kem::{kem::Decapsulate, ml_kem_768::DecapsulationKey, B32, Seed, Ciphertext, MlKem768};
use sha2::Sha256;
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::{Zeroize, Zeroizing};

pub const BACKUP_LEN: usize = 1220;
pub const RECOVERY_LEN: usize = 104;
const HEADER_LEN: usize = 1172;
const BACKUP_MAGIC: &[u8; 8] = b"MSTRBKP1";
const RECOVERY_MAGIC: &[u8; 8] = b"MSTRKEY1";

fn random<const N: usize>() -> Result<Zeroizing<[u8; N]>, ()> {
    let mut bytes = Zeroizing::new([0u8; N]);
    getrandom::getrandom(bytes.as_mut()).map_err(|_| ())?;
    Ok(bytes)
}
fn decapsulation_key(recovery: &[u8]) -> Result<DecapsulationKey, ()> {
    // Seed is the preferred FIPS-203 key representation, avoiding untrusted
    // expanded-key parsing. This copy is explicitly wiped after construction.
    let mut seed = Seed::try_from(&recovery[8..72]).map_err(|_| ())?;
    let key = DecapsulationKey::from_seed(seed.clone());
    seed.as_mut_slice().zeroize();
    Ok(key)
}
fn aead_key(pq: &[u8], classical: &[u8], salt: &[u8]) -> Result<Zeroizing<[u8; 32]>, ()> {
    let mut ikm = Zeroizing::new([0u8; 64]);
    ikm[..32].copy_from_slice(pq);
    ikm[32..].copy_from_slice(classical);
    let mut key = Zeroizing::new([0u8; 32]);
    Hkdf::<Sha256>::new(Some(salt), ikm.as_ref())
        .expand(b"MolStr/hybrid-backup/v1/ML-KEM-768+X25519/AES-256-GCM", key.as_mut())
        .map_err(|_| ())?;
    Ok(key)
}
pub fn create(secret: &[u8]) -> Result<(Vec<u8>, Zeroizing<Vec<u8>>), ()> {
    if secret.len() != 32 { return Err(()); }
    let mut recovery = Zeroizing::new(vec![0u8; RECOVERY_LEN]);
    recovery[..8].copy_from_slice(RECOVERY_MAGIC);
    getrandom::getrandom(&mut recovery[8..]).map_err(|_| ())?;
    let dk = decapsulation_key(&recovery)?;
    // ML-KEM's explicit randomness API is used only with OS-generated uniform
    // bytes, not a password, timestamp or application PRNG.
    let mut m = B32::try_from(random::<32>()?.as_slice()).map_err(|_| ())?;
    let (ct, mut pq) = dk.encapsulation_key().encapsulate_deterministic(&m);
    m.as_mut_slice().zeroize();
    let recipient_secret = StaticSecret::from(<[u8; 32]>::try_from(&recovery[72..104]).map_err(|_| ())?);
    let recipient_public = PublicKey::from(&recipient_secret);
    let ephemeral = StaticSecret::from(*random::<32>()?);
    let shared = ephemeral.diffie_hellman(&recipient_public);
    if !shared.was_contributory() { pq.as_mut_slice().zeroize(); return Err(()); }
    let mut backup = vec![0u8; HEADER_LEN];
    backup[..8].copy_from_slice(BACKUP_MAGIC);
    backup[8..1096].copy_from_slice(ct.as_slice());
    backup[1096..1128].copy_from_slice(PublicKey::from(&ephemeral).as_bytes());
    backup[1128..1160].copy_from_slice(random::<32>()?.as_ref());
    backup[1160..1172].copy_from_slice(random::<12>()?.as_ref());
    let key_result = aead_key(pq.as_slice(), shared.as_bytes(), &backup[1128..1160]);
    pq.as_mut_slice().zeroize();
    let key = key_result?;
    let cipher = Aes256Gcm::new_from_slice(key.as_ref()).map_err(|_| ())?;
    let encrypted = cipher.encrypt(Nonce::from_slice(&backup[1160..1172]), Payload {
        msg: secret, aad: &backup,
    }).map_err(|_| ())?;
    backup.extend_from_slice(&encrypted);
    if backup.len() != BACKUP_LEN { return Err(()); }
    Ok((backup, recovery))
}
pub fn restore(backup: &[u8], recovery: &[u8]) -> Result<Zeroizing<Vec<u8>>, ()> {
    if backup.len() != BACKUP_LEN || recovery.len() != RECOVERY_LEN ||
        &backup[..8] != BACKUP_MAGIC || &recovery[..8] != RECOVERY_MAGIC { return Err(()); }
    let dk = decapsulation_key(recovery)?;
    let ct = Ciphertext::<MlKem768>::try_from(&backup[8..1096]).map_err(|_| ())?;
    let mut pq = dk.decapsulate(&ct);
    let secret = StaticSecret::from(<[u8; 32]>::try_from(&recovery[72..104]).map_err(|_| ())?);
    let public = PublicKey::from(<[u8; 32]>::try_from(&backup[1096..1128]).map_err(|_| ())?);
    let shared = secret.diffie_hellman(&public);
    if !shared.was_contributory() { pq.as_mut_slice().zeroize(); return Err(()); }
    let key_result = aead_key(pq.as_slice(), shared.as_bytes(), &backup[1128..1160]);
    pq.as_mut_slice().zeroize();
    let key = key_result?;
    let cipher = Aes256Gcm::new_from_slice(key.as_ref()).map_err(|_| ())?;
    let plain = Zeroizing::new(cipher.decrypt(Nonce::from_slice(&backup[1160..1172]), Payload {
        msg: &backup[HEADER_LEN..], aad: &backup[..HEADER_LEN],
    }).map_err(|_| ())?);
    if plain.len() != 32 { return Err(()); }
    Ok(plain)
}
pub fn self_test() -> bool {
    if !crate::backup_kat::known_answer() { return false; }
    let secret = Zeroizing::new([1u8; 32]);
    let Ok((mut backup, recovery)) = create(secret.as_ref()) else { return false; };
    let Ok(restored) = restore(&backup, &recovery) else { return false; };
    if restored.as_slice() != &secret[..] { return false; }
    backup[BACKUP_LEN - 1] ^= 1;
    restore(&backup, &recovery).is_err()
}

/// # Safety
/// Caller supplies disjoint, live buffers of the specified exact sizes. Output
/// buffers are zeroed on entry; no partial result is returned on failure.
#[no_mangle]
pub unsafe extern "C" fn molstr_backup_create(secret: *const u8, secret_len: usize,
    backup: *mut u8, backup_len: usize, recovery: *mut u8, recovery_len: usize) -> i32 {
    if secret.is_null() || backup.is_null() || recovery.is_null() || secret_len != 32 ||
        backup_len != BACKUP_LEN || recovery_len != RECOVERY_LEN { return 0; }
    let output = unsafe { std::slice::from_raw_parts_mut(backup, backup_len) };
    let recover_output = unsafe { std::slice::from_raw_parts_mut(recovery, recovery_len) };
    output.fill(0); recover_output.fill(0);
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let input = unsafe { std::slice::from_raw_parts(secret, secret_len) };
        let Ok((sealed, key)) = create(input) else { return false; };
        output.copy_from_slice(&sealed); recover_output.copy_from_slice(&key); true
    })).unwrap_or(false) as i32
}
/// # Safety
/// Caller supplies disjoint, live buffers with exact declared lengths.
#[no_mangle]
pub unsafe extern "C" fn molstr_backup_restore(backup: *const u8, backup_len: usize,
    recovery: *const u8, recovery_len: usize, secret: *mut u8, secret_len: usize) -> i32 {
    if backup.is_null() || recovery.is_null() || secret.is_null() || backup_len != BACKUP_LEN ||
        recovery_len != RECOVERY_LEN || secret_len != 32 { return 0; }
    let output = unsafe { std::slice::from_raw_parts_mut(secret, secret_len) };
    output.fill(0);
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let input = unsafe { std::slice::from_raw_parts(backup, backup_len) };
        let key = unsafe { std::slice::from_raw_parts(recovery, recovery_len) };
        let Ok(plain) = restore(input, key) else { return false; };
        output.copy_from_slice(&plain); true
    })).unwrap_or(false) as i32
}
#[no_mangle]
pub extern "C" fn molstr_pq_self_test() -> i32 {
    std::panic::catch_unwind(self_test).unwrap_or(false) as i32
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn round_trip_and_randomness() {
        assert!(self_test());
        let (a, ka) = create(&[2; 32]).unwrap();
        let (b, kb) = create(&[2; 32]).unwrap();
        assert_ne!(a,b); assert_ne!(*ka,*kb);
        assert_eq!(*restore(&a,&ka).unwrap(), vec![2;32]);
        assert!(restore(&a,&kb).is_err());
    }
    #[test] fn every_byte_is_authenticated() {
        let (a,k) = create(&[3;32]).unwrap();
        for i in 0..BACKUP_LEN { let mut changed=a.clone(); changed[i]^=1; assert!(restore(&changed,&k).is_err(),"backup byte {i}"); }
        // The X25519 clamped bits are semantically equivalent keys. The
        // recovery container itself is not authenticated independently; changing
        // the ML-KEM implicit-rejection seed also preserves valid decryptions.
        for i in [0,8,72,90] { let mut changed=k.to_vec(); changed[i]^=8; assert!(restore(&a,&changed).is_err()); changed.zeroize(); }
    }
    #[test] fn malformed_lengths_and_low_order_key() {
        let (a,k) = create(&[4;32]).unwrap();
        assert!(create(&[0;31]).is_err());
        for n in [0,1,100,BACKUP_LEN-1] { assert!(restore(&a[..n],&k).is_err()); }
        assert!(restore(&a,&k[..103]).is_err());
        let mut changed=a.clone(); changed[1096..1128].fill(0); assert!(restore(&changed,&k).is_err());
    }
}
