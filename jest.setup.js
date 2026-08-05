/* global jest */

require('react-native-gesture-handler/jestSetup');

jest.mock('react-native-reanimated', () => {
  const React = require('react');
  const { View } = require('react-native');
  return {
    __esModule: true,
    default: { View },
    runOnJS: callback => callback,
    useAnimatedStyle: factory => factory(),
    useSharedValue: initialValue => React.useRef({ value: initialValue }).current,
    withSpring: value => value,
  };
});

jest.mock('@shopify/react-native-skia', () => {
  const React = require('react');
  const { View } = require('react-native');
  const MockNode = ({ children, ...props }) => React.createElement(View, props, children);
  return {
    Canvas: MockNode,
    Group: MockNode,
    Line: MockNode,
    Rect: MockNode,
    RoundedRect: MockNode,
  };
});
