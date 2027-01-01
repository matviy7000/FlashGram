import Foundation
import UIKit
import AsyncDisplayKit
import Display
import TelegramPresentationData

final class AuthorizationSequenceSplashControllerNode: ASDisplayNode {
    private let theme: PresentationTheme
    private let ggStorm = GGAuthorizationStorm() // GHOST: the theme behind the login screens
    
    init(theme: PresentationTheme) {
        self.theme = theme
        
        super.init()
        
        self.setViewBlock({
            return UITracingLayerView()
        })
        
        self.backgroundColor = GGAuthorizationStorm.backgroundColor(theme: theme) // GHOST: see above
        self.view.disablesInteractiveTransitionGestureRecognizer = true
    }
    
    func containerLayoutUpdated(_ layout: ContainerViewLayout, navigationBarHeight: CGFloat, transition: ContainedViewLayoutTransition) {
        self.ggStorm.update(in: self.view, size: layout.size, theme: self.theme) // GHOST: see above
    }
}
