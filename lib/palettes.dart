/// Palette di colori per categorie, ispirate ai set reali di penne ed evidenziatori.
class NamedColor {
  const NamedColor(this.name, this.argb);
  final String name;
  final int argb;
}

class ColorCategory {
  const ColorCategory(this.name, this.colors);
  final String name;
  final List<NamedColor> colors;
}

const List<ColorCategory> colorCategories = [
  ColorCategory('Neon', [
    NamedColor('Giallo neon', 0xFFFFEB00),
    NamedColor('Verde neon', 0xFF7CFC00),
    NamedColor('Arancio neon', 0xFFFF9F00),
    NamedColor('Rosa neon', 0xFFFF4FB4),
    NamedColor('Rosso neon', 0xFFFF3B3B),
    NamedColor('Lilla neon', 0xFFC77DFF),
    NamedColor('Blu neon', 0xFF38B6FF),
    NamedColor('Turchese neon', 0xFF00E5D4),
  ]),
  ColorCategory('Pastello', [
    NamedColor('Lilla', 0xFFD6C6EC),
    NamedColor('Menta', 0xFFB9E8D0),
    NamedColor('Giallo crema', 0xFFFFF1A8),
    NamedColor('Rosa cipria', 0xFFF9C6D3),
    NamedColor('Pesca', 0xFFFFD3B0),
    NamedColor('Azzurro', 0xFFB8DCF5),
    NamedColor('Salvia', 0xFFC9DDB5),
    NamedColor('Lavanda', 0xFFC8C9F0),
    NamedColor('Corallo', 0xFFF7B5A8),
    NamedColor('Sabbia', 0xFFE9DCC4),
  ]),
  ColorCategory('Classici', [
    NamedColor('Nero', 0xFF111111),
    NamedColor('Blu', 0xFF1E4FD8),
    NamedColor('Rosso', 0xFFD62828),
    NamedColor('Verde', 0xFF1E8C3A),
    NamedColor('Viola', 0xFF6F2DBD),
    NamedColor('Arancio', 0xFFF07800),
    NamedColor('Marrone', 0xFF7A4A1E),
    NamedColor('Rosa', 0xFFE0457B),
    NamedColor('Azzurro', 0xFF0096D6),
  ]),
  ColorCategory('Inchiostri', [
    NamedColor('Blu notte', 0xFF14213D),
    NamedColor('Blu-nero', 0xFF1C2541),
    NamedColor('Blu reale', 0xFF233D9C),
    NamedColor('Verde bottiglia', 0xFF0B4F3C),
    NamedColor('Bordeaux', 0xFF6D1A36),
    NamedColor('Seppia', 0xFF5B3A1E),
    NamedColor('Grafite', 0xFF3A3A3C),
    NamedColor('Viola scuro', 0xFF3C1A5B),
  ]),
  ColorCategory('Naturali', [
    NamedColor('Terracotta', 0xFFC0603B),
    NamedColor('Ocra', 0xFFC9962B),
    NamedColor('Oliva', 0xFF6B7A2E),
    NamedColor('Cioccolato', 0xFF4E2E1E),
    NamedColor('Ruggine', 0xFF9A3B1A),
    NamedColor('Muschio', 0xFF4F6B3A),
    NamedColor('Ardesia', 0xFF4A5A6A),
    NamedColor('Argilla', 0xFFB8836A),
  ]),
  ColorCategory('Metallici', [
    NamedColor('Oro', 0xFFD4AF37),
    NamedColor('Argento', 0xFFB8BCC2),
    NamedColor('Bronzo', 0xFFB0743A),
    NamedColor('Rame', 0xFFB87333),
    NamedColor('Oro rosa', 0xFFE0A899),
    NamedColor('Canna di fucile', 0xFF53565C),
  ]),
  ColorCategory('Grigi', [
    NamedColor('Bianco', 0xFFFFFFFF),
    NamedColor('Grigio 1', 0xFFE0E0E0),
    NamedColor('Grigio 2', 0xFFBDBDBD),
    NamedColor('Grigio 3', 0xFF9E9E9E),
    NamedColor('Grigio 4', 0xFF757575),
    NamedColor('Grigio 5', 0xFF525252),
    NamedColor('Grigio 6', 0xFF333333),
    NamedColor('Nero', 0xFF000000),
  ]),
];
