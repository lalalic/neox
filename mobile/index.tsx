import {AppRegistry} from 'react-native';
import {registerRootComponent} from 'expo';
import {JobsScreen} from './src/JobsScreen';
import {ReactChatRoot,ReactReviewRoot,ReactConnectorRoot,ReactPracticeRoot} from './src/nativeScreens';

// The installed Swift host requests these stable module names (NeoPractice
// needs native runtime neo-mobile-native-12 or newer). It owns
// one runtime and protected sessions; screens and presentation ship by OTA.
registerRootComponent(JobsScreen);
AppRegistry.registerComponent('NeoChat', () => ReactChatRoot);
AppRegistry.registerComponent('NeoReview', () => ReactReviewRoot);
AppRegistry.registerComponent('NeoConnector', () => ReactConnectorRoot);
AppRegistry.registerComponent('NeoPractice', () => ReactPracticeRoot);
