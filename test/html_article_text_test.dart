import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/ui/render/html_article_text.dart';

void main() {
  test('basic HTML structure becomes readable text and Markdown formatting',
      () {
    final text = htmlArticleText(
        '<h1>Title</h1><p>Hello <b>bold</b> and <i>emphasis</i> &amp; friends.</p><ul><li>First</li><li>Second</li></ul><blockquote>A quotation</blockquote>');
    expect(text, contains('# Title'));
    expect(text, contains('**bold**'));
    expect(text, contains('*emphasis*'));
    expect(text, contains('& friends.'));
    expect(text, contains('- First'));
    expect(text, contains('- Second'));
    expect(text, contains('> A quotation'));
  });
  test('active content, styles and handlers never become reader instructions',
      () {
    final text = htmlArticleText(
        '<div style="background:url(https://bad.invalid)"><script>secretScript()</script><style>secretCSS</style><svg><text>secretSVG</text></svg><iframe src="https://bad.invalid">secretFrame</iframe><form>secretForm</form><p onclick="secretClick()">Visible paragraph</p></div>');
    expect(text, contains('Visible paragraph'));
    for (final hidden in [
      'secretScript',
      'secretCSS',
      'secretSVG',
      'secretFrame',
      'secretForm',
      'secretClick',
      'bad.invalid'
    ]) {
      expect(text, isNot(contains(hidden)));
    }
  });
  test('unsafe links lose destinations; only explicit secure links survive',
      () {
    final text = htmlArticleText(
        '<a href="javascript:alert(1)">Danger label</a><a href="file:///etc/passwd">File label</a><a href="https://127.0.0.1/a">Private label</a><a href="https://example.com/article">Safe label</a>');
    expect(text, contains('Danger label'));
    expect(text, contains('File label'));
    expect(text, isNot(contains('javascript:')));
    expect(text, isNot(contains('file:')));
    expect(text, isNot(contains('127.0.0.1')));
    expect(text, contains('[Safe label](<https://example.com/article>)'));
  });
  test('images/media are placeholders and their resource URLs are omitted', () {
    final text = htmlArticleText(
        '<img src="https://bad.invalid/track" alt="A photo"><video src="https://bad.invalid/movie"></video><audio src="https://bad.invalid/audio"></audio>');
    expect(text, contains('Image unavailable'));
    expect(text, contains('A photo'));
    expect(text, contains('Embedded media not loaded'));
    expect(text, isNot(contains('bad.invalid')));
  });
  test('opt-in image projection keeps only validated URL and inert alt', () {
    final text = htmlArticleText(
        '<img src="https://example.com/photo.png" alt="Nice [photo]" onerror="steal()">'
        '<img src="javascript:alert(1)"><img src="https://127.0.0.1/private">',
        includeImages: true);
    expect(text, contains('https://example.com/photo.png'));
    expect(text, contains('![Nice'));
    expect(text, contains('omitted for safety'));
    expect(text, isNot(contains('steal')));
    expect(text, isNot(contains('javascript:')));
    expect(text, isNot(contains('127.0.0.1')));
  });
  test('literal code cannot terminate a fence or inject a rendered image', () {
    final text = htmlArticleText(
        '<pre>```\n![track](https://bad.invalid/image)\n```</pre>');
    expect(text, contains('    ```'));
    expect(text, contains('    ![track]'));
  });
  test('deep and large DOM projections stop at explicit limits', () {
    final deep =
        htmlArticleText('${'<div>' * 40}Hidden deep text${'</div>' * 40}');
    expect(deep, contains('preview limited'));
    expect(deep, isNot(contains('Hidden deep text')));
    final wide = htmlArticleText(List.filled(3000, '<b>x</b>').join());
    expect(wide, contains('preview limited'));
    expect(wide.length, lessThan(193000));
  });
}
