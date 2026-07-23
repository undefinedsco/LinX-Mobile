import {
  PodFileError,
  decodeUTF8,
} from '../src/linx/files/domain';

describe('strict UTF-8 decoding', () => {
  test('decodes ASCII, multibyte text, supplementary characters, and a BOM', () => {
    expect(decodeUTF8(new Uint8Array([0x48, 0x69]))).toBe('Hi');
    expect(
      decodeUTF8(
        new Uint8Array([
          0xef, 0xbb, 0xbf, 0xe4, 0xbd, 0xa0, 0xf0, 0x9f, 0x93, 0x81,
        ]),
      ),
    ).toBe('你📁');
  });

  test.each([
    [0x80],
    [0xc0, 0xaf],
    [0xe0, 0x80, 0xaf],
    [0xed, 0xa0, 0x80],
    [0xf4, 0x90, 0x80, 0x80],
    [0xf0, 0x9f, 0x93],
  ])('rejects invalid UTF-8 bytes: %j', (...values: number[]) => {
    expect(() => decodeUTF8(new Uint8Array(values))).toThrow(
      expect.objectContaining<Partial<PodFileError>>({
        code: 'invalidTextEncoding',
      }),
    );
  });
});
