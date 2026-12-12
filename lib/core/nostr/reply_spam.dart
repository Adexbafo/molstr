final RegExp _spamLinkPattern = RegExp(r'https?://\S+', caseSensitive: false);

final RegExp _spamIncentivePattern = RegExp(
  r'\b('
  r'airdrops?|'
  r'giveaways?|'
  r'rewards?|'
  r'allocations?|'
  r'bonus|'
  r'presale|'
  r'whitelist|'
  r'vouchers?|'
  r'jackpot|'
  r'prize\s+pool|'
  r'reward\s+pool|'
  r'(?:free|token|eth|btc|sol|usdt|usdc|nft|crypto)\s+drops?|'
  r'drops?\s+is\s+live|'
  r'free\s+(?:[a-z0-9$]{2,10}\s+)?(?:tokens?|coins?|sats|btc|eth|sol|usdt|usdc|nfts?)'
  r')\b',
  caseSensitive: false,
);

final RegExp _spamActionPattern = RegExp(
  r'\b('
  r'claim(?:ing)?|'
  r'(?:connect|link|sync|validate|scan|check)\s+(?:your\s+)?wallet|'
  r'check\s+if\s+your\s+wallet|'
  r'verify\s+(?:your\s+)?(?:wallet|eligibility)|'
  r'check\s+(?:your\s+)?eligibility|'
  r'eligible|'
  r'qualif(?:y|ies|ied)|'
  r'mint\s+now|'
  r'redeem\s+now|'
  r'grab\s+yours'
  r')\b',
  caseSensitive: false,
);

final RegExp _referralLinkPattern = RegExp(
  r'https?://\S*[?&](?:ref|referral|invite|aff)=[a-z0-9_-]{3,}',
  caseSensitive: false,
);

final RegExp _cryptoWalletContextPattern = RegExp(
  r'\b(wallet|eth|btc|sol|usdt|usdc|token|airdrop|drop|reward|claim|mint)\b',
  caseSensitive: false,
);

/// Local, reviewable heuristic for unsolicited scam replies (crypto airdrops,
/// wallet drainers, fake token drops, and referral spam). Never deletes data:
/// callers hide matching replies behind a user-toggleable filter chip.
bool isLikelyReplySpam(String content) {
  if (content.isEmpty) return false;
  if (!_spamLinkPattern.hasMatch(content)) return false;

  if (_spamIncentivePattern.hasMatch(content) &&
      _spamActionPattern.hasMatch(content)) {
    return true;
  }

  if (_referralLinkPattern.hasMatch(content) &&
      _cryptoWalletContextPattern.hasMatch(content) &&
      (_spamIncentivePattern.hasMatch(content) ||
          _spamActionPattern.hasMatch(content))) {
    return true;
  }

  return false;
}
