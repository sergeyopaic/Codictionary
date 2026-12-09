import '../data/backup/create_backup_files.dart';
import '../data/backup/json_backup_codec.dart';
import '../data/local_server/claude_services.dart';
import '../data/local_server/local_server_client.dart';
import '../data/local_server/local_server_storage.dart';
import '../data/remote/deepl_translator.dart';
import '../data/remote/openai_explainer.dart';
import '../data/repositories/settings_repository_impl.dart';
import '../data/repositories/vocabulary_repository_impl.dart';
import '../data/repositories/word_repository_impl.dart';
import '../data/storage/create_storage_service.dart';
import '../data/storage/safe_json_storage.dart';
import '../domain/services/backup_files.dart';
import '../domain/services/translator.dart';
import '../domain/services/word_explainer.dart';
import '../domain/usecases/add_word.dart';
import '../domain/usecases/backup.dart';
import '../domain/usecases/explain_word.dart';
import '../domain/usecases/get_all_words.dart';
import '../domain/usecases/get_vocabularies.dart';
import '../domain/usecases/manage_vocabularies.dart';
import '../domain/usecases/recover_words.dart';
import '../domain/usecases/remove_word.dart';
import '../domain/usecases/reorder_words.dart';
import '../domain/usecases/restore_word.dart';
import '../domain/usecases/settings.dart';
import '../domain/usecases/translate_word.dart';
import '../domain/usecases/update_word.dart';
import '../presentation/app_scope.dart';
import 'app_config.dart';

/// The only place that connects domain contracts to data implementations.
///
/// [buildUseCases] wires a given storage and external services (tests pass
/// fakes); [buildProductionUseCases] adds the real platform storage and API
/// clients. Each call builds an independent object graph: no global state.
AppUseCases buildUseCases({
  required StorageService storage,
  required WordExplainer explainer,
  required Translator translator,
  required BackupFiles backupFiles,
}) {
  // One repository instance per storage: it serializes read–modify–write.
  final words = WordRepositoryImpl(storage);
  final vocabularies = VocabularyRepositoryImpl(storage);
  final export = ExportDictionary(words, vocabularies, const JsonBackupCodec());
  return AppUseCases(
    getAllWords: GetAllWords(words),
    addWord: AddWord(words),
    updateWord: UpdateWord(words),
    restoreWord: RestoreWord(words),
    removeWord: RemoveWord(words),
    reorderWords: ReorderWords(words),
    recoverWords: RecoverWords(words),
    explainWord: ExplainWord(explainer),
    translateWord: TranslateWord(translator),
    getVocabularies: GetVocabularies(vocabularies),
    createVocabulary: CreateVocabulary(vocabularies),
    updateVocabulary: UpdateVocabulary(vocabularies),
    deleteVocabulary: DeleteVocabulary(vocabularies),
    restoreVocabulary: RestoreVocabulary(vocabularies),
    setWordInVocabulary: SetWordInVocabulary(vocabularies),
    exportDictionary: export,
    parseBackup: ParseBackup(const JsonBackupCodec()),
    replaceDictionary: ReplaceDictionary(
      words,
      vocabularies,
      export,
      backupFiles,
    ),
    saveBackupFile: SaveBackupFile(export, backupFiles),
    backupFiles: BackupFileAccess(backupFiles),
    loadSettings: LoadSettings(SettingsRepositoryImpl(storage)),
    saveSettings: SaveSettings(SettingsRepositoryImpl(storage)),
  );
}

AppUseCases buildProductionUseCases(AppConfig config) => buildUseCases(
  storage: createStorageService(),
  explainer: OpenAiExplainer(config.openAiApiKey),
  translator: DeepLTranslator(config.deeplApiKey),
  backupFiles: createBackupFiles(),
);

/// The app served by the local Codictionary server (`tools/serve.dart`):
/// data lives on the computer, Claude writes explanations and translations.
/// [picker] is the platform file chooser for restoring from another file.
AppUseCases buildLocalServerUseCases(
  LocalServerClient server,
  LocalServerStatus status, {
  BackupFiles? picker,
}) => buildUseCases(
  storage: SafeJsonStorage(
    LocalServerBackend(server),
    wordsKey: 'dictionary.json',
    vocabsKey: 'vocabularies.json',
    settingsKey: 'settings.json',
  ),
  explainer: ClaudeExplainer(server, isAvailable: status.explain),
  translator: ClaudeTranslator(server, isAvailable: status.translate),
  backupFiles: LocalServerBackupFiles(server, picker: picker),
);
