import {AppRegistry} from 'react-native';
import {registerRootComponent} from 'expo';
import {JobsScreen} from './src/JobsScreen';
import {ReactChatRoot,ReactReviewRoot,ReactConnectorRoot} from './src/nativeScreens';

// The installed Swift host requests these four stable module names. It owns
// one runtime and protected sessions; screens and presentation ship by OTA.
registerRootComponent(JobsScreen);
AppRegistry.registerComponent('NeoChat', () => ReactChatRoot);
AppRegistry.registerComponent('NeoReview', () => ReactReviewRoot);
AppRegistry.registerComponent('NeoConnector', () => ReactConnectorRoot);
