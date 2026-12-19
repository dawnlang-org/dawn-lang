cuda_tile.module @m {
  entry @swiglu_bwd_bf16_tail(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %2 = make_tensor_view %1, shape = [17, 257], strides = [257, 1] : tensor_view<17x257xbf16, strides=[257, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11 = load_view_tko weak %3[%4, %8] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xbf16>, token
    %12 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %13 = make_tensor_view %12, shape = [17, 257], strides = [257, 1] : tensor_view<17x257xbf16, strides=[257, 1]>
    %14 = make_partition_view %13 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %15, %16 = load_view_tko weak %14[%4, %8] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xbf16>, token
    %17 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %18 = make_tensor_view %17, shape = [17, 257], strides = [257, 1] : tensor_view<17x257xbf16, strides=[257, 1]>
    %19 = make_partition_view %18 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %20, %21 = load_view_tko weak %19[%4, %8] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xbf16>, token
    %22 = ftof %10 rounding<nearest_even> : tile<32x128xbf16> -> tile<32x128xf32>
    %23 = ftof %15 rounding<nearest_even> : tile<32x128xbf16> -> tile<32x128xf32>
    %24 = ftof %20 rounding<nearest_even> : tile<32x128xbf16> -> tile<32x128xf32>
    %25 = negf %23 : tile<32x128xf32>
    %26 = exp %25 : tile<32x128xf32>
    %27 = constant <f32: 1.0> : tile<32x128xf32>
    %28 = addf %27, %26 rounding<nearest_even> : tile<32x128xf32>
    %29 = divf %27, %28 rounding<nearest_even> : tile<32x128xf32>
    %30 = mulf %23, %29 rounding<nearest_even> : tile<32x128xf32>
    %31 = constant <f32: 1.0> : tile<32x128xf32>
    %32 = subf %31, %29 rounding<nearest_even> : tile<32x128xf32>
    %33 = mulf %23, %32 rounding<nearest_even> : tile<32x128xf32>
    %34 = constant <f32: 1.0> : tile<32x128xf32>
    %35 = addf %34, %33 rounding<nearest_even> : tile<32x128xf32>
    %36 = mulf %29, %35 rounding<nearest_even> : tile<32x128xf32>
    %37 = mulf %22, %24 rounding<nearest_even> : tile<32x128xf32>
    %38 = mulf %37, %36 rounding<nearest_even> : tile<32x128xf32>
    %39 = ftof %38 rounding<nearest_even> : tile<32x128xf32> -> tile<32x128xbf16>
    %40 = mulf %22, %30 rounding<nearest_even> : tile<32x128xf32>
    %41 = ftof %40 rounding<nearest_even> : tile<32x128xf32> -> tile<32x128xbf16>
    %42 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
    %43 = make_tensor_view %42, shape = [17, 257], strides = [257, 1] : tensor_view<17x257xbf16, strides=[257, 1]>
    %44 = make_partition_view %43 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %45 = store_view_tko weak %39, %44[%4, %8] token=%0 : tile<32x128xbf16>, partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    %46 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %47 = make_tensor_view %46, shape = [17, 257], strides = [257, 1] : tensor_view<17x257xbf16, strides=[257, 1]>
    %48 = make_partition_view %47 : partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %49 = store_view_tko weak %41, %48[%4, %8] token=%45 : tile<32x128xbf16>, partition_view<tile=(32x128), padding_value = zero, tensor_view<17x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
