package shop

import java.math.BigDecimal

@JvmRecord
data class Customer(val name: String)

@JvmRecord
data class Order(val id: Long, val customer: Customer, val total: BigDecimal)
