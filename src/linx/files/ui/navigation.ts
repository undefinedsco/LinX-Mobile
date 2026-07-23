import type { DestinationMode } from './DestinationPickerScreen';

export type FilesStackParamList = {
  FilesBrowser: undefined;
  FileDetail: { entryUrl: string };
  TextEditor: { entryUrl: string };
  DestinationPicker: {
    mode: DestinationMode;
    sourceUrls: string[];
  };
};
