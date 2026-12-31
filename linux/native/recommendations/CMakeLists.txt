find_path(VIDERE_STEMMER_INCLUDE NAMES libstemmer.h REQUIRED)
find_library(VIDERE_STEMMER_LIBRARY NAMES stemmer REQUIRED)
find_package(ICU REQUIRED COMPONENTS uc i18n)

add_library(videre_ranking STATIC
  rank.cpp rank.h ranking_p.h shelves.h learning.h music.cpp video.cpp words.cpp words.h lexicon.h)
target_include_directories(videre_ranking PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/.."
  PRIVATE "${VIDERE_STEMMER_INCLUDE}")
target_link_libraries(videre_ranking PUBLIC Qt6::Core Qt6::Gui
  PRIVATE "${VIDERE_STEMMER_LIBRARY}" ICU::uc ICU::i18n)

get_filename_component(ranking_package "${CMAKE_CURRENT_SOURCE_DIR}/../../../packages/videre_recommendations" ABSOLUTE)
set(ranking_resources "${ranking_package}/android/src/main/resources/neuro")
file(GLOB ranking_stop_words CONFIGURE_DEPENDS "${ranking_resources}/stop/*.txt")
qt_add_resources(videre_ranking videre_ranking_words
  PREFIX "/videre/neuro" BASE "${ranking_resources}"
  FILES ${ranking_stop_words} "${ranking_resources}/keys/unstemmed.txt"
  "${ranking_resources}/fold/hant-hans.txt")
install(FILES "${ranking_package}/LICENSE" "${ranking_package}/THIRD_PARTY_NOTICES.txt"
  "${ranking_package}/linux/licenses/LICENSE-APACHE-2.0.txt"
  DESTINATION "${CMAKE_INSTALL_DATADIR}/licenses/videre/recommendations")

add_library(videre_recommendation_controls STATIC
  controls.cpp controls.h choices.cpp choices.h preferences.h ratings.h profile_signals.h)
target_link_libraries(videre_recommendation_controls PUBLIC videre_core)

if(BUILD_TESTING)
  add_executable(videre_recommendation_controls_test controls_test.cpp)
  target_link_libraries(videre_recommendation_controls_test PRIVATE videre_recommendation_controls Qt6::Test)
  add_test(NAME videre_recommendation_controls COMMAND videre_recommendation_controls_test)
  set_tests_properties(videre_recommendation_controls PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
  add_executable(videre_ranking_test rank_test.cpp)
  target_link_libraries(videre_ranking_test PRIVATE videre_ranking Qt6::Test)
  add_test(NAME videre_ranking COMMAND videre_ranking_test)
  add_executable(videre_profile_signals_test profile_signals_test.cpp profile_signals.h)
  target_link_libraries(videre_profile_signals_test PRIVATE videre_core Qt6::Test)
  add_test(NAME videre_profile_signals COMMAND videre_profile_signals_test)
endif()
