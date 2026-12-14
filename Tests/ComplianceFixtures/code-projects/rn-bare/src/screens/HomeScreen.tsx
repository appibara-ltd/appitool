import React from 'react';
import { WebView } from 'react-native-webview';
import { GoogleSignin } from '@react-native-google-signin/google-signin';

export function HomeScreen() {
  // GoogleSignin.signIn() in a comment is not a call
  const login = () => GoogleSignin.signIn();
  return <WebView source={{ uri: 'https://shop.example.com' }} />;
}
