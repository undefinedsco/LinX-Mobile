import type { DestinationMode } from './DestinationPickerScreen';

export type FilesStackParamList = {
  FilesBrowser: undefined;
  FileDetail: { entryUrl: string };
  TextEditor: { entryUrl: string };
  StructuredResource: { entryUrl: string };
  PendingChanges: undefined;
  DestinationPicker: {
    mode: DestinationMode;
    sourceUrls: string[];
  };
};
