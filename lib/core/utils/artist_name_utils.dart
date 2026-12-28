// A single slash only separates names when a space follows it, so "Daft Punk/
// Panda Bear" is split while "AC/DC" is preserved.
final _artistSeparator = RegExp(
  r'\s*(?:[&;,]|//|/(?=\s)|\s+(?:ft\.|featuring|feat\.?|x)\s+)\s*',
  caseSensitive: false,
);

List<String> splitArtistNames(String artistNames) => artistNames
    .split(_artistSeparator)
    .map((name) => name.trim())
    .where((name) => name.isNotEmpty)
    .toSet()
    .toList();
