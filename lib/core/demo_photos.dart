/// Bundled images supplied for the Carps demo and its sample photo pickers.
abstract final class DemoPhotos {
  static const pickleball = 'assets/images/cover_pickleball.jpg';
  static const nightmare = 'assets/images/cover_nightmare.jpg';
  static const bookclub = 'assets/images/cover_bookclub.jpg';
  static const foodcrawl = 'assets/images/cover_foodcrawl.jpg';
  static const intramuros = 'assets/images/cover_intramuros.jpg';
  static const openai = 'assets/images/cover_openai.jpg';

  /// Plain gradient covers in the CARPS palette.
  static const gradients = [
    'assets/images/cover_gradient_01_black_orange.jpg',
    'assets/images/cover_gradient_02_orange_red.jpg',
    'assets/images/cover_gradient_03_white_orange.jpg',
    'assets/images/cover_gradient_04_red_black.jpg',
    'assets/images/cover_gradient_05_black_red_orange.jpg',
    'assets/images/cover_gradient_06_white_orange_red.jpg',
    'assets/images/cover_gradient_07_orange_glow_on_black.jpg',
    'assets/images/cover_gradient_08_white_glow_orange_red.jpg',
    'assets/images/cover_gradient_09_red_glow_on_black.jpg',
    'assets/images/cover_gradient_10_black_red_white.jpg',
  ];

  static const all = [
    pickleball, nightmare, bookclub, foodcrawl, intramuros, openai,
    ...gradients,
  ];
}
