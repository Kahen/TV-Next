enum NativeAlternateSubscriptionSearch {
    static func candidates(_ sites: [NativeSubscription.Site], excluding key: String,
                           signedIn: Bool) -> [NativeSubscription.Site] {
        sites.filter {
            $0.key != key && $0.searchable && !$0.hidden && $0.supported &&
                $0.quickSearch != false && $0.changeable != false && ($0.type != 3 || signedIn)
        }
    }

    static func matches(_ items: [NativeMediaItem], title: String) -> [NativeMediaItem] {
        items.prefix(NativeCrossSiteSearch.maxItemsPerPage).filter {
            $0.name.utf8.elementsEqual(title.utf8) && $0.folder != true && ($0.action ?? "").isEmpty
        }
    }
}
