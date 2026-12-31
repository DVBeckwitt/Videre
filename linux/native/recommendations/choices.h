// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "preferences.h"

namespace videre::preferences {

QStringList subscriptionSuggestions(const Store &store, bool music);
QList<StarterArtist> artistSuggestions(const Store &store);
bool saveStarterArtists(Store &store, const QList<StarterArtist> &picks);
bool saveImport(Store &store, bool music, const QStringList &terms);
bool saveInterests(Store &store, bool music, const QStringList &interests, const QStringList &imported);
void resetLearning(Store &store, bool music, qint64 now);
void setPlaylistExclusion(Store &store, const QString &id, bool excluded);

}
