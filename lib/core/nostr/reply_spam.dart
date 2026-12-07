/// Conservative, local-only heuristic: a promotional incentive, a request to
/// act, and a web link must all be present. This is not a safety verdict;
/// legitimate replies can match and spam can evade it. Callers must make
/// filtered replies easy to review and never delete or report them.
bool isLikelyReplySpam(String content) {
  final text = content.toLowerCase();
  final hasWebLink =
      RegExp(r'https?://[^\s]+', caseSensitive: false).hasMatch(text);
  final incentive = RegExp(
          r'\b(airdrop|bonus|reward|rewards|giveaway|allocation|distribution)\b')
      .hasMatch(text);
  final action = RegExp(
          r'\b(claim|verify|verification|eligible|eligibility|connect|audit|redeem)\b')
      .hasMatch(text);
  return hasWebLink && incentive && action;
}
