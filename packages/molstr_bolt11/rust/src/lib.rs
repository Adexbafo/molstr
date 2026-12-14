use lightning_invoice::Bolt11Invoice;

/// Returns true only if the BOLT11 parser accepts all of its checks, including
/// the secp256k1 invoice signature. This alone does not authenticate a payee,
/// validate a zap request, enforce network/expiry or prove settlement.
pub fn valid_invoice(value: &str) -> bool {
    if value.is_empty() || value.len() > 4096 || !value.is_ascii() {
        return false;
    }
    value.parse::<Bolt11Invoice>().is_ok()
}

/// # Safety
/// `data` must point to `len` readable bytes allocated by the caller. It must
/// not be null; the caller must keep it alive for the entire call.
#[no_mangle]
pub unsafe extern "C" fn molstr_bolt11_validate(data: *const u8, len: usize) -> i32 {
    if data.is_null() || len == 0 || len > 4096 {
        return 0;
    }
    std::panic::catch_unwind(|| {
        // SAFETY: The caller must supply a valid non-null buffer of `len`
        // bytes; Dart supplies an owned allocation and frees it after return.
        let bytes = unsafe { std::slice::from_raw_parts(data, len) };
        std::str::from_utf8(bytes).map(valid_invoice).unwrap_or(false)
    }).unwrap_or(false) as i32
}

mod backup;

mod backup_kat;
