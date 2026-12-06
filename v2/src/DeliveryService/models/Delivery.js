const mongoose = require('mongoose')
const DeliverySchema = new mongoose.Schema({
    Order: {
        type: Object,
        required: true
    },
    PaymentOnDelivery: {
        type: Boolean,
        required: true
    },
    EstimatedDeliveryTime:{
        type: Date,
        required: true
    },
    DeliveredBy: {
        type: String,
        required: true
    },
    Address: {
        type: String,
        required: true
    },
    Delivered: {
        type: Boolean,
        required: true
    },
    // Idempotency key: the order's correlationId, or the SQS MessageId when a message has none.
    // A redelivered DELIVERY message hits the unique index instead of creating a second record.
    correlationId: {
        type: String,
        unique: true,
        sparse: true
    }
})

const Delivery = mongoose.model('Delivery', DeliverySchema)
module.exports = Delivery