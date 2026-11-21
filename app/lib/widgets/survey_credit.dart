import 'package:flutter/material.dart';

import 'curated_viewer.dart' show openExternalLink;

/// Keep the viewer's required photographer credit and its licence beside the image.
class SurveyCredit extends StatelessWidget {
  const SurveyCredit(this.credit, {super.key});

  final String credit;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    if (!credit.contains('D. Lang (Perimeter Institute)')) {
      return Text('Credit: $credit', style: style);
    }
    final link = style?.copyWith(decoration: TextDecoration.underline);
    return Wrap(spacing: 8, children: [
      InkWell(
        onTap: () => openExternalLink('https://www.legacysurvey.org/acknowledgment/'),
        child: Text(credit, style: link),
      ),
      InkWell(
        onTap: () => openExternalLink('https://creativecommons.org/licenses/by/4.0/'),
        child: Text('CC BY 4.0', style: link),
      ),
    ]);
  }
}
