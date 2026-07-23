/* eslint-disable no-bitwise -- UTF-8 decoding is defined in bit fields. */
import { PodFileError } from './errors';

const BYTE_ORDER_MARK = [0xef, 0xbb, 0xbf] as const;
const CODE_UNIT_CHUNK_SIZE = 4096;

/**
 * Decodes UTF-8 without replacement characters. Invalid, overlong, surrogate,
 * and out-of-range sequences are rejected so an editor can never silently
 * save corrupted text back to the Pod.
 */
export function decodeUTF8(bytes: Uint8Array): string {
  let index =
    bytes.length >= 3 &&
    bytes[0] === BYTE_ORDER_MARK[0] &&
    bytes[1] === BYTE_ORDER_MARK[1] &&
    bytes[2] === BYTE_ORDER_MARK[2]
      ? 3
      : 0;
  let result = '';
  const codeUnits: number[] = [];

  const flush = () => {
    if (codeUnits.length > 0) {
      result += String.fromCharCode(...codeUnits);
      codeUnits.length = 0;
    }
  };
  const appendCodePoint = (codePoint: number) => {
    if (codePoint <= 0xffff) {
      codeUnits.push(codePoint);
    } else {
      const value = codePoint - 0x10000;
      codeUnits.push(0xd800 + (value >> 10), 0xdc00 + (value & 0x3ff));
    }
    if (codeUnits.length >= CODE_UNIT_CHUNK_SIZE) {
      flush();
    }
  };
  const continuation = (offset: number): number => {
    const value = bytes[index + offset];
    if (value === undefined || (value & 0xc0) !== 0x80) {
      throw new PodFileError('invalidTextEncoding');
    }
    return value;
  };

  while (index < bytes.length) {
    const first = bytes[index];
    if (first <= 0x7f) {
      appendCodePoint(first);
      index += 1;
      continue;
    }

    if (first >= 0xc2 && first <= 0xdf) {
      const second = continuation(1);
      appendCodePoint(((first & 0x1f) << 6) | (second & 0x3f));
      index += 2;
      continue;
    }

    if (first >= 0xe0 && first <= 0xef) {
      const second = continuation(1);
      const third = continuation(2);
      if (
        (first === 0xe0 && second < 0xa0) ||
        (first === 0xed && second >= 0xa0)
      ) {
        throw new PodFileError('invalidTextEncoding');
      }
      appendCodePoint(
        ((first & 0x0f) << 12) |
          ((second & 0x3f) << 6) |
          (third & 0x3f),
      );
      index += 3;
      continue;
    }

    if (first >= 0xf0 && first <= 0xf4) {
      const second = continuation(1);
      const third = continuation(2);
      const fourth = continuation(3);
      if (
        (first === 0xf0 && second < 0x90) ||
        (first === 0xf4 && second >= 0x90)
      ) {
        throw new PodFileError('invalidTextEncoding');
      }
      appendCodePoint(
        ((first & 0x07) << 18) |
          ((second & 0x3f) << 12) |
          ((third & 0x3f) << 6) |
          (fourth & 0x3f),
      );
      index += 4;
      continue;
    }

    throw new PodFileError('invalidTextEncoding');
  }

  flush();
  return result;
}
