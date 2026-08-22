//
//  Item.swift
//  MailSentry
//
//  Created by Akash Sathish on 8/22/26.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
