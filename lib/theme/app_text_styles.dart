import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class AppTextStyles {
  AppTextStyles._();

  static const String _font = 'Poppins';

  static TextStyle get display => GoogleFonts.poppins(
        fontSize: 32,
        fontWeight: FontWeight.bold,
        color: Colors.black87,
      );

  static TextStyle get pageTitle => GoogleFonts.poppins(
        fontSize: 24,
        fontWeight: FontWeight.bold,
        color: Colors.black87,
      );

  static TextStyle get sectionHeader => GoogleFonts.poppins(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: Colors.black87,
      );

  static TextStyle get cardTitle => GoogleFonts.poppins(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: Colors.black,
      );

  static TextStyle get cardTitleGrey => GoogleFonts.poppins(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: Colors.black54,
      );

  static TextStyle get tabLabel => GoogleFonts.poppins(
        fontSize: 20,
        fontWeight: FontWeight.w600,
        color: Colors.black87,
      );

  static TextStyle get bodyLarge => GoogleFonts.poppins(
        fontSize: 16,
        fontWeight: FontWeight.w400,
        color: Colors.black87,
      );

  static TextStyle get bodyMedium => GoogleFonts.poppins(
        fontSize: 14,
        fontWeight: FontWeight.w400,
        color: Colors.black54,
      );

  static TextStyle get bodySmall => GoogleFonts.poppins(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        color: Colors.black54,
      );

  static TextStyle get caption => GoogleFonts.poppins(
        fontSize: 11,
        fontWeight: FontWeight.w400,
        color: Colors.black87,
      );

  static TextStyle get captionMuted => GoogleFonts.poppins(
        fontSize: 11,
        fontWeight: FontWeight.w400,
        color: Colors.black45,
      );

  static TextStyle get badge => GoogleFonts.poppins(
        fontSize: 10,
        fontWeight: FontWeight.w500,
        color: Colors.black,
      );

  static TextStyle get badgeSmall => GoogleFonts.poppins(
        // 7px original -> +10% (7.7) -> +20% (9.24) -> +20% more (11.088),
        // to match the enlarged badge container in page3.dart's _badge()
        // (labels were running out of room).
        fontSize: 11.088,
        fontWeight: FontWeight.w500,
        color: Colors.black,
      );

  static TextStyle get buttonPrimary => GoogleFonts.poppins(
        fontSize: 16,
        fontWeight: FontWeight.w500,
        color: Colors.black,
      );

  static TextStyle get buttonLarge => GoogleFonts.poppins(
        fontSize: 18,
        fontWeight: FontWeight.w500,
        color: Colors.black,
      );

  static TextStyle get buttonSecondary => GoogleFonts.poppins(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: Colors.black,
      );

  static TextStyle get statValue => GoogleFonts.poppins(
        fontSize: 24,
        fontWeight: FontWeight.bold,
        color: Colors.black,
      );

  static TextStyle get statLabel => GoogleFonts.poppins(
        fontSize: 10,
        fontWeight: FontWeight.w400,
        color: Colors.white,
      );

  static ThemeData theme(Color accent) {
    return ThemeData(
      textTheme: TextTheme(
        displayLarge: display,
        headlineMedium: pageTitle,
        bodyLarge: bodyLarge,
        bodyMedium: bodyMedium,
        labelLarge: buttonPrimary,
      ),
    );
  }
}
