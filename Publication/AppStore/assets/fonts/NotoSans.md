# Kazakh fallback for Manrope

Manrope lacks ten glyphs used by Kazakh Cyrillic: Ә Ғ Қ Ң Ұ ә ғ қ ң ұ.
These two subsets of [Noto Sans](https://github.com/notofonts/noto-fonts)
fill only those gaps. They have their own family name, Malysh Kazakh, and
are used only by the Kazakh studio template. The original Manrope file
and the Russian / English font stack are untouched.

Sources: Noto Sans Regular and Bold from the Debian Noto distribution,
with SHA-256
`89c3c497f618fdaa0b2d1e98fef93582f28c71debd2c4a8cdf41f190ced2909d`
and `e83493c945848ecd4a9ad0f6d19164541a0d3e23a9c952304a00a46e00272ac5`
respectively. Use fontTools subset with Unicode U+0492, U+0493, U+049A,
U+049B, U+04A2, U+04A3, U+04B0, U+04B1, U+04D8 and U+04D9; the bundled
copies retain the source copyright/license name records. The subset is
distributed under the [SIL Open Font License](NotoSans-OFL.txt).
