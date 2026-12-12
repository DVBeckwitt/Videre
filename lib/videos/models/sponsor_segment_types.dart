import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:json_annotation/json_annotation.dart';

import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';

@JsonEnum(valueField: 'segmentName')
enum SponsorSegmentType {
  sponsor('sponsor'),
  selfpromo('selfpromo'),
  interaction('interaction'),
  intro('intro'),
  outro('outro'),
  preview('preview'),
  musicOffTopic('music_offtopic'),
  filler('filler');

  final String segmentName;

  const SponsorSegmentType(this.segmentName);
  String settingsName() => '$sponsorBlockPrefix$name';

  // Once SponsorBlock is enabled, these are the initially selected categories.
  bool isEnabled(String? savedValue) => savedValue == null
      ? this == SponsorSegmentType.sponsor ||
          this == SponsorSegmentType.musicOffTopic
      : savedValue == 'true';

  static bool serviceEnabled(IDbClient owner) =>
      owner.getSettings(useSponsorBlockSettingName)?.value == 'true';

  static Iterable<SponsorSegmentType> selectedCategories(IDbClient owner) =>
      values.where((type) =>
          type.isEnabled(owner.getSettings(type.settingsName())?.value));

  static String getLabel(SponsorSegmentType type, AppLocalizations locals) {
    switch (type) {
      case SponsorSegmentType.sponsor:
        return locals.sponsorBlockCategorySponsor;
      case SponsorSegmentType.selfpromo:
        return locals.sponsorBlockCategoryUnpaidSelfPromo;
      case SponsorSegmentType.interaction:
        return locals.sponsorBlockCategoryInteraction;
      case SponsorSegmentType.intro:
        return locals.sponsorBlockCategoryIntro;
      case SponsorSegmentType.outro:
        return locals.sponsorBlockCategoryOutro;
      case SponsorSegmentType.preview:
        return locals.sponsorBlockCategoryPreview;
      case SponsorSegmentType.musicOffTopic:
        return locals.sponsorBlockCategoryMusicOffTopic;
      case SponsorSegmentType.filler:
        return locals.sponsorBlockCategoryFiller;
    }
  }

  static String getDescription(
      SponsorSegmentType type, AppLocalizations locals) {
    switch (type) {
      case SponsorSegmentType.sponsor:
        return locals.sponsorBlockCategorySponsorDescription;
      case SponsorSegmentType.selfpromo:
        return locals.sponsorBlockCategoryUnpaidSelfPromoDescription;
      case SponsorSegmentType.interaction:
        return locals.sponsorBlockCategoryInteractionDescription;
      case SponsorSegmentType.intro:
        return locals.sponsorBlockCategoryIntroDescription;
      case SponsorSegmentType.outro:
        return locals.sponsorBlockCategoryOutroDescription;
      case SponsorSegmentType.preview:
        return locals.sponsorBlockCategoryPreviewDescription;
      case SponsorSegmentType.musicOffTopic:
        return locals.sponsorBlockCategoryMusicOffTopicDescription;
      case SponsorSegmentType.filler:
        return locals.sponsorBlockCategoryFillerDescription;
    }
  }
}
